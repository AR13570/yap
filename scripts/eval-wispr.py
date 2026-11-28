#!/usr/bin/env python3
"""Measures how close Yap's output is to a set of reference dictations.

Each clip in the manifest is a 16 kHz mono WAV with two reference texts for the same audio
(`asrText`, what the reference recogniser heard, and `formattedText`, what it pasted), the
terms that were on screen (`axContext`) and the user's dictionary (`dictionaryContext`).

Three tracks, each run through `yap-helper batch-eval`, the same steps as the app:

  A  audio only: no screen, no vocabulary
  B  audio + the clip's own screen terms and dictionary
  C  audio + 100 unrelated screen terms from other clips and code identifiers in capitals.
     Nothing here was said, so the output should match track A word for word.

Closeness is 1 - WER over the whole split, after lowercasing and dropping punctuation.

  scripts/eval-wispr.py --split dev --label baseline
  scripts/eval-wispr.py --split dev --tracks A --reuse-audio   # text rules only, in a second
  scripts/eval-wispr.py --split test --label final

Tune on `dev` only. `test` is later in time and is for checking a finished change once.
Needs only the Python standard library.
"""

import argparse
import difflib
import hashlib
import json
import os
import random
import re
import statistics
import subprocess
import sys
import time
import unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_MANIFEST = Path.home() / "Library/Caches/yap/wispr-bench/manifest.json"
DEFAULT_OUT = Path.home() / "Library/Caches/yap/wispr-bench/runs"

# Identifiers as they appear in editors and terminals. None of them is ever dictated, so any
# of them turning up in a transcript is a corruption.
CODE_IDENTIFIERS = [
    "YAP_CODESIGN_IDENTITY", "IDENTITY", "NSWindow", "NSApplication", "AXUIElement", "MAX_RETRIES",
    "API_KEY", "NODE_ENV", "DEFAULT_TIMEOUT", "HTTP_STATUS", "README", "TODO", "FIXME", "DEBUG",
    "WARNING", "ERROR", "STATUS", "ENABLED", "UPDATE", "SELECT", "INSERT", "WHERE", "RETURN",
    "CONTENT_TYPE", "USER_AGENT", "BASE_URL", "DATABASE_URL", "IS_ENABLED", "CGEventTap",
    "kAXValueAttribute", "MLComputeUnits", "DispatchQueue", "useEffect", "getServerSideProps",
]
NOISE_TERMS = 100


# ---------------------------------------------------------------------------------------------
# Scoring


def normalize(text):
    """Lowercased words with punctuation dropped, so only the words themselves are compared."""
    text = unicodedata.normalize("NFKC", text).lower()
    text = text.replace("’", "'").replace("‘", "'")
    # List markers the formatter adds at the start of a line.
    text = re.sub(r"(?m)^\s*(?:[-*•]|\d{1,2}[.)])\s+", " ", text)
    # Apostrophes inside a word are part of it; everything else that is not a letter or digit splits.
    text = re.sub(r"(?<=[a-z0-9])'(?=[a-z])", "\x00", text)
    text = re.sub(r"[^a-z0-9\x00]+", " ", text)
    return text.replace("\x00", "'").split()


def edit_counts(reference, hypothesis):
    """Word-level edit distance between two word lists."""
    previous = list(range(len(hypothesis) + 1))
    for i, ref_word in enumerate(reference, 1):
        current = [i] + [0] * len(hypothesis)
        for j, hyp_word in enumerate(hypothesis, 1):
            current[j] = min(previous[j - 1] + (ref_word != hyp_word), previous[j] + 1, current[j - 1] + 1)
        previous = current
    return previous[-1]


def closeness(pairs):
    """1 - WER over all (reference, hypothesis) pairs, as a percentage."""
    errors = words = 0
    for reference, hypothesis in pairs:
        ref, hyp = normalize(reference), normalize(hypothesis)
        errors += edit_counts(ref, hyp)
        words += len(ref)
    return 100 * (1 - errors / words) if words else 0.0


def percentile(values, fraction):
    if not values:
        return 0.0
    ordered = sorted(values)
    position = fraction * (len(ordered) - 1)
    low = int(position)
    high = min(low + 1, len(ordered) - 1)
    return ordered[low] + (ordered[high] - ordered[low]) * (position - low)


# ---------------------------------------------------------------------------------------------
# Tracks


def ordinary_words():
    """English words from the system dictionary, to tell names from everyday words. The
    dictionary lists names too, capitalised; those are skipped."""
    try:
        return {line.strip() for line in open("/usr/share/dict/words") if line.strip().islower()}
    except OSError:
        return set()


ORDINARY = ordinary_words()


def is_ordinary(word):
    return any(form in ORDINARY for form in (word, word.removesuffix("s"), word.removesuffix("ed"), word.removesuffix("ing")))


def similarity(a, b):
    longest = max(len(a), len(b))
    return 1 - edit_counts(list(a), list(b)) / longest if longest else 1.0


def noise_for(clip, pool):
    """100 screen terms from other clips that have nothing to do with this one, plus the code
    identifiers.

    A term is left out when the clip says it, or says a name it could be a spelling of: the
    recordings share one speaker, so another clip's screen may show "Leena" where this clip's
    reference writes "Lina", and choosing between those is the job of track B. Terms that
    resemble an everyday word the clip says stay in ("iMessage" for "message"), because trading
    an everyday word for a screen term is exactly the corruption this track looks for.
    """
    spoken = set(normalize(clip["asrText"]) + normalize(clip["formattedText"]))
    names = [word for word in spoken if len(word) >= 3 and not is_ordinary(word)]
    own = {term.lower() for term in clip["axContext"] + clip["dictionaryContext"]}

    def related(term):
        words = normalize(term)
        if any(word in spoken for word in words):
            return True
        return any(similarity(word, name) >= 0.6 for word in words for name in names)

    candidates = [term for term in pool if term.lower() not in own and not related(term)]
    # The same noise for a clip on every run, so two runs can be compared clip by clip.
    seed = int(hashlib.sha256(clip["id"].encode()).hexdigest()[:8], 16)
    rng = random.Random(seed)
    rng.shuffle(candidates)
    return candidates[:NOISE_TERMS] + CODE_IDENTIFIERS


def requests_for(track, clips, pool, reuse):
    """One batch-eval request per clip. `reuse` maps clip id to an earlier raw transcript."""
    requests = []
    for clip in clips:
        request = {"id": clip["id"]}
        if reuse is not None:
            request["transcript"] = reuse[clip["id"]]
        else:
            request["wav"] = clip["wavPath"]
        if track == "B":
            request["screen"] = clip["axContext"]
            request["vocabulary"] = clip["dictionaryContext"]
        elif track == "C":
            request["screen"] = noise_for(clip, pool)
        requests.append(request)
    return requests


def run_helper(helper, model, runs, requests, extra_args=None):
    command = [str(helper), "batch-eval", "--runs", str(runs)] + (["--model", model] if model else []) + (extra_args or [])
    payload = "\n".join(json.dumps(request) for request in requests) + "\n"
    started = time.time()
    result = subprocess.run(command, input=payload, capture_output=True, text=True)
    if result.returncode != 0:
        sys.exit(f"batch-eval failed:\n{result.stderr[-2000:]}")
    rows = [json.loads(line) for line in result.stdout.splitlines() if line.strip()]
    if len(rows) != len(requests):
        sys.exit(f"batch-eval returned {len(rows)} results for {len(requests)} clips")
    return {row["id"]: row for row in rows}, time.time() - started


def summarize(track, clips, rows):
    timings = [rows[clip["id"]]["transcribeMs"] for clip in clips if "transcribeMs" in rows[clip["id"]]]
    return {
        "track": track,
        "clips": len(clips),
        "vsAsr": round(closeness((clip["asrText"], rows[clip["id"]]["text"]) for clip in clips), 2),
        "vsFormatted": round(closeness((clip["formattedText"], rows[clip["id"]]["text"]) for clip in clips), 2),
        "rawVsAsr": round(closeness((clip["asrText"], rows[clip["id"]]["raw"]) for clip in clips), 2),
        "medianMs": round(statistics.median(timings), 1) if timings else None,
        "p95Ms": round(percentile(timings, 0.95), 1) if timings else None,
    }


def clip_errors(clip, row):
    reference = normalize(clip["formattedText"])
    return edit_counts(reference, normalize(row["text"]))


def word_changes(before, after):
    """The runs of words that differ between two texts."""
    a, b = before.split(), after.split()
    return [
        (" ".join(a[i1:i2]), " ".join(b[j1:j2]))
        for tag, i1, i2, j1, j2 in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes()
        if tag != "equal"
    ]


def noise_regressions(clips, quiet, noisy):
    """Clips whose words changed when unrelated terms were put on screen."""
    changed = []
    for clip in clips:
        before, after = quiet[clip["id"]]["text"], noisy[clip["id"]]["text"]
        if normalize(before) != normalize(after):
            changed.append({
                "id": clip["id"], "index": clip["index"], "quiet": before, "noisy": after,
                "errorsQuiet": clip_errors(clip, quiet[clip["id"]]),
                "errorsNoisy": clip_errors(clip, noisy[clip["id"]]),
            })
    return changed


# ---------------------------------------------------------------------------------------------


def find_helper():
    for candidate in [
        ROOT / "native/.build/arm64-apple-macosx/release/yap-helper",
        ROOT / "native/.build/release/yap-helper",
    ]:
        if candidate.exists():
            return candidate
    sys.exit("yap-helper is not built. Run: cd native && swift build -c release --arch arm64")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--split", choices=["dev", "test"], default="dev")
    parser.add_argument("--tracks", default="A,B,C", help="comma-separated: A, B, C")
    parser.add_argument("--model", help="model id; default is the helper's configured model")
    parser.add_argument("--helper", type=Path, help="path to a built yap-helper")
    parser.add_argument("--label", default="run", help="name for this run in the log")
    parser.add_argument("--limit", type=int, help="only the first N clips of the split")
    parser.add_argument("--runs", type=int, default=1, help="transcribe each clip N times and keep the fastest time")
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT, help="where per-clip results and the log go")
    parser.add_argument(
        "--reuse-audio", metavar="LABEL", nargs="?", const="", default=None,
        help="skip the model and re-run only the text steps on the raw transcripts of an earlier "
        "run (this label by default). Fast, but does not redo the audio check of screen terms.")
    parser.add_argument("--no-fdt", action="store_true", help="disable FDT-66m-v5 disfluency model (rules only)")
    parser.add_argument("--show", type=int, default=0, help="print the N clips furthest from the formatted reference")
    parser.add_argument("--json", action="store_true", help="print the summary as JSON")
    args = parser.parse_args()

    manifest = json.loads(args.manifest.read_text())
    clips = [clip for clip in manifest if clip["split"] == args.split]
    # Noise for dev clips comes from dev screens only, so nothing from test reaches a dev run.
    sources = {"dev"} | {args.split}
    pool = sorted({term for clip in manifest if clip["split"] in sources for term in clip["axContext"]})
    if args.limit:
        clips = clips[: args.limit]
    tracks = [track.strip().upper() for track in args.tracks.split(",") if track.strip()]
    helper = args.helper or find_helper()
    args.out.mkdir(parents=True, exist_ok=True)

    def results_path(label, track):
        return args.out / f"{args.split}-{label}-{track}.json"

    results, summaries = {}, []
    for track in tracks:
        reuse = None
        if args.reuse_audio is not None:
            source = results_path(args.reuse_audio or args.label, track)
            if not source.exists():
                source = results_path(args.reuse_audio or args.label, "A")
            if not source.exists():
                sys.exit(f"no earlier run to reuse at {source}")
            reuse = {clip_id: row["raw"] for clip_id, row in json.loads(source.read_text()).items()}
        extra = ["--no-fdt"] if args.no_fdt else []
        rows, seconds = run_helper(helper, args.model, args.runs, requests_for(track, clips, pool, reuse), extra_args=extra)
        results[track] = rows
        if reuse is None:
            results_path(args.label, track).write_text(json.dumps(rows, indent=1, sort_keys=True))
        summary = summarize(track, clips, rows)
        summary["seconds"] = round(seconds, 1)
        summaries.append(summary)

    regressions = None
    if "A" in results and "C" in results:
        regressions = noise_regressions(clips, results["A"], results["C"])

    record = {
        "label": args.label, "split": args.split, "model": args.model, "clips": len(clips),
        "time": time.strftime("%Y-%m-%d %H:%M:%S"), "textOnly": args.reuse_audio is not None,
        "tracks": summaries,
        "noiseChangedClips": None if regressions is None else len(regressions),
        "noiseWorseClips": None if regressions is None
        else sum(1 for r in regressions if r["errorsNoisy"] > r["errorsQuiet"]),
    }
    with open(args.out / "log.jsonl", "a") as log:
        log.write(json.dumps(record) + "\n")

    if args.json:
        print(json.dumps({**record, "noise": regressions}, indent=1))
        return

    print(f"{args.label}: {args.split}, {len(clips)} clips" + (" (text steps only)" if record["textOnly"] else ""))
    print(f"{'track':<6}{'vs asrText':>12}{'vs formatted':>14}{'raw vs asr':>12}{'median ms':>11}{'p95 ms':>9}")
    for s in summaries:
        median = "-" if s["medianMs"] is None else f"{s['medianMs']:.0f}"
        p95 = "-" if s["p95Ms"] is None else f"{s['p95Ms']:.0f}"
        print(f"{s['track']:<6}{s['vsAsr']:>11.2f}%{s['vsFormatted']:>13.2f}%{s['rawVsAsr']:>11.2f}%{median:>11}{p95:>9}")
    if regressions is not None:
        worse = record["noiseWorseClips"]
        print(f"screen noise changed {len(regressions)} of {len(clips)} clips ({worse} for the worse)")
        for r in regressions:
            changes = ", ".join(f"{before!r} -> {after!r}" for before, after in word_changes(r["quiet"], r["noisy"]))
            print(f"  #{r['index']} errors {r['errorsQuiet']} -> {r['errorsNoisy']}: {changes}")

    if args.show:
        track = "B" if "B" in results else tracks[0]
        ranked = sorted(clips, key=lambda clip: -clip_errors(clip, results[track][clip["id"]]))
        print(f"\nfurthest from the formatted reference (track {track}):")
        for clip in ranked[: args.show]:
            row = results[track][clip["id"]]
            print(f"  #{clip['index']} ({clip_errors(clip, row)} errors, {clip['duration']:.0f}s)")
            print(f"      ref: {clip['formattedText']!r}")
            print(f"      yap: {row['text']!r}")


if __name__ == "__main__":
    main()
