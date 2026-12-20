#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Trim leading boot/black frames and trailing dead tail from a simctl recordVideo MP4.

Uses reference PNGs captured by WalkthroughVideoTests (start.png / end.png) plus markers.json
timestamps to find exact frame-accurate trim points, re-encodes VFR simctl output via input-seek
`-ss <start> -i raw.mp4 -t <dur>` to 30fps CFR H.264 yuv420p with +faststart, and verifies BOTH
paused-state frames (amber text in upper stage during [paused_offset - 3s .. +14s]) AND ViewerView
presence (dark full-screen audio viewer near the end) on the FINAL encoded MP4.
"""
import argparse
import json
import os
import re
import subprocess
import sys

SAMPLE_W = 64
SAMPLE_H = 64
SAMPLE_FPS = 10
FRAME_BYTES = SAMPLE_W * SAMPLE_H * 3


def probe_duration(path: str) -> float:
    out = subprocess.check_output(
        [
            "ffprobe",
            "-v",
            "error",
            "-show_entries",
            "format=duration",
            "-of",
            "default=noprint_wrappers=1:nokey=1",
            path,
        ],
        text=True,
    ).strip()
    return float(out)


def load_ref_rgb(png_path: str) -> bytes:
    raw = subprocess.check_output(
        [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "error",
            "-i",
            png_path,
            "-vf",
            f"scale={SAMPLE_W}:{SAMPLE_H}",
            "-frames:v",
            "1",
            "-f",
            "rawvideo",
            "-pix_fmt",
            "rgb24",
            "-",
        ]
    )
    if len(raw) != FRAME_BYTES:
        raise ValueError(f"Unexpected ref RGB size {len(raw)} for {png_path}")
    return raw


def mad(a: bytes, b: bytes) -> float:
    return sum(abs(x - y) for x, y in zip(a, b)) / len(a)


def count_paused_frames(video_path: str, start_t: float, end_t: float) -> tuple[int, int]:
    """Count 5fps frames in [start_t, end_t] showing the amber paused notice (`|| 已暂停 · 当前未录制`)."""
    cmd = [
        "ffmpeg",
        "-hide_banner",
        "-loglevel",
        "error",
        "-ss",
        f"{start_t:.3f}",
        "-to",
        f"{end_t:.3f}",
        "-i",
        video_path,
        "-vf",
        "fps=5,crop=iw*0.6:ih*0.26:iw*0.2:ih*0.12,scale=200:120",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgb24",
        "-",
    ]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    assert proc.stdout is not None
    frame_size = 200 * 120 * 3
    matched = 0
    max_amber = 0
    while True:
        buf = proc.stdout.read(frame_size)
        if len(buf) < frame_size:
            break
        amber = 0
        for i in range(0, frame_size, 3):
            r, g, b = buf[i], buf[i + 1], buf[i + 2]
            if r >= 130 and g >= 85 and (r - b) >= 45 and (g - b) >= 25:
                amber += 1
        if amber > max_amber:
            max_amber = amber
        if amber >= 50:
            matched += 1
    proc.wait()
    if proc.returncode != 0:
        raise RuntimeError(f"ffmpeg paused-frame scan failed with code {proc.returncode}")
    return matched, max_amber


def count_viewer_frames(video_path: str, start_t: float, end_t: float) -> int:
    """Count 2fps frames in [start_t, end_t] showing the pure-black full-screen audio ViewerView."""
    cmd = [
        "ffmpeg",
        "-hide_banner",
        "-loglevel",
        "error",
        "-ss",
        f"{start_t:.3f}",
        "-to",
        f"{end_t:.3f}",
        "-i",
        video_path,
        "-vf",
        "fps=2,crop=iw*0.85:ih*0.50:0:ih*0.08,scale=160:120",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgb24",
        "-",
    ]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    assert proc.stdout is not None
    frame_size = 160 * 120 * 3
    total_px = 160 * 120
    matched = 0
    while True:
        buf = proc.stdout.read(frame_size)
        if len(buf) < frame_size:
            break
        black = 0
        for i in range(0, frame_size, 3):
            if buf[i] <= 3 and buf[i + 1] <= 3 and buf[i + 2] <= 3:
                black += 1
        if black / total_px >= 0.70:
            matched += 1
    proc.wait()
    if proc.returncode != 0:
        raise RuntimeError(f"ffmpeg viewer-frame scan failed with code {proc.returncode}")
    return matched


def max_mid_freeze_seconds(video_path: str, duration: float) -> float:
    """Return longest freeze duration (s) in the middle of the video (excluding first 6s and last 4s)."""
    proc = subprocess.run(
        [
            "ffmpeg",
            "-hide_banner",
            "-nostats",
            "-i",
            video_path,
            "-an",
            "-vf",
            "scale=320:-2,format=gray,freezedetect=n=0.002:d=7.5",
            "-f",
            "null",
            "-",
        ],
        capture_output=True,
        text=True,
    )
    worst = 0.0
    for s_str, d_str in re.findall(r"freeze_start: ([\d.]+).*?freeze_duration: ([\d.]+)", proc.stderr, re.S):
        s, d = float(s_str), float(d_str)
        if s >= 6.0 and s < max(6.0, duration - 4.0) and d > worst:
            worst = d
    return worst


def scan_video_mads(
    video_path: str,
    start_ref: bytes | None,
    end_ref: bytes | None,
) -> tuple[list[float], list[float]]:
    cmd = [
        "ffmpeg",
        "-hide_banner",
        "-loglevel",
        "error",
        "-i",
        video_path,
        "-vf",
        f"fps={SAMPLE_FPS},scale={SAMPLE_W}:{SAMPLE_H}",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgb24",
        "-",
    ]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    assert proc.stdout is not None
    start_mads: list[float] = []
    end_mads: list[float] = []
    while True:
        buf = proc.stdout.read(FRAME_BYTES)
        if len(buf) < FRAME_BYTES:
            break
        if start_ref is not None:
            start_mads.append(mad(buf, start_ref))
        if end_ref is not None:
            end_mads.append(mad(buf, end_ref))
    proc.wait()
    if proc.returncode != 0:
        raise RuntimeError(f"ffmpeg scan failed with code {proc.returncode}")
    return start_mads, end_mads


def compute_trim_window(
    raw_duration: float,
    start_mads: list[float],
    end_mads: list[float],
    meta: dict | None,
    rec_start_epoch: float | None,
) -> tuple[float, float]:
    expected_dur = None
    fallback_start = 0.0
    if meta:
        s_ep = meta.get("start_epoch")
        e_ep = meta.get("end_epoch")
        if isinstance(s_ep, (int, float)) and isinstance(e_ep, (int, float)) and e_ep > s_ep:
            expected_dur = float(e_ep - s_ep)
        if isinstance(s_ep, (int, float)) and rec_start_epoch is not None:
            fallback_start = max(0.0, float(s_ep - rec_start_epoch))

    # 1. Locate exact start frame (earliest match of start.png in first 65% of video, stepped +0.45s so status bar/tab bar settle).
    start_t = fallback_start
    if start_mads:
        search_limit = max(1, int(len(start_mads) * 0.65))
        best_s = min(start_mads[:search_limit])
        print(f"start.png best MAD={best_s:.2f} (scanned {search_limit} frames)", file=sys.stderr)
        if best_s < 12.0:
            threshold = min(12.0, best_s + 1.5)
            for idx, val in enumerate(start_mads[:search_limit]):
                if val <= threshold:
                    start_t = min(raw_duration - 1.0, idx / SAMPLE_FPS + 0.45)
                    break
        else:
            print(f"start.png MAD too high ({best_s:.2f}), falling back to epoch offset {fallback_start:.2f}s", file=sys.stderr)

    # 2. Locate exact end frame near start_t + expected_dur (using last matching frame so Library dismiss completes cleanly).
    end_t = raw_duration
    if end_mads:
        if expected_dur is not None:
            lo = max(int((start_t + expected_dur - 12.0) * SAMPLE_FPS), int((start_t + 15.0) * SAMPLE_FPS))
            hi = min(len(end_mads), int((start_t + expected_dur + 6.0) * SAMPLE_FPS) + 1)
            lo = min(lo, max(0, len(end_mads) - 1))
            if hi > lo:
                window = end_mads[lo:hi]
                best_e = min(window)
                print(f"end.png windowed best MAD={best_e:.2f} in [{lo/SAMPLE_FPS:.1f}s, {hi/SAMPLE_FPS:.1f}s]", file=sys.stderr)
                if best_e < 12.0:
                    threshold = min(12.0, best_e + 1.5)
                    last_rel = max(i for i, v in enumerate(window) if v <= threshold)
                    end_t = min(raw_duration, (lo + last_rel) / SAMPLE_FPS + 0.15)
                else:
                    end_t = min(raw_duration, start_t + expected_dur + 0.2)
            else:
                end_t = min(raw_duration, start_t + expected_dur + 0.2)
        else:
            min_idx = min(len(end_mads) - 1, int((start_t + 20.0) * SAMPLE_FPS))
            tail = end_mads[min_idx:]
            best_e = min(tail)
            if best_e < 12.0:
                threshold = min(12.0, best_e + 1.5)
                last_match = max(i for i, v in enumerate(tail) if v <= threshold)
                end_t = min(raw_duration, (min_idx + last_match) / SAMPLE_FPS + 0.15)

    if end_t <= start_t + 10.0:
        print(f"Warning: computed window [{start_t:.2f}, {end_t:.2f}] too short; clamping to raw end", file=sys.stderr)
        end_t = raw_duration

    return round(start_t, 3), round(end_t, 3)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--marker-dir", required=True)
    parser.add_argument("--rec-start-epoch", type=float, default=None)
    args = parser.parse_args()

    raw_duration = probe_duration(args.input)
    print(f"Raw video: {args.input}, duration={raw_duration:.2f}s", file=sys.stderr)

    start_png = os.path.join(args.marker_dir, "start.png")
    end_png = os.path.join(args.marker_dir, "end.png")
    paused_png = os.path.join(args.marker_dir, "paused.png")
    meta_path = os.path.join(args.marker_dir, "markers.json")

    start_ref = load_ref_rgb(start_png) if os.path.isfile(start_png) else None
    end_ref = load_ref_rgb(end_png) if os.path.isfile(end_png) else None
    meta = None
    if os.path.isfile(meta_path):
        with open(meta_path) as f:
            meta = json.load(f)

    start_mads, end_mads = scan_video_mads(args.input, start_ref, end_ref)
    start_t, end_t = compute_trim_window(raw_duration, start_mads, end_mads, meta, args.rec_start_epoch)
    trim_dur = round(end_t - start_t, 3)
    print(f"Trimming to [{start_t:.3f}s, {end_t:.3f}s] (dur={trim_dur:.2f}s)", file=sys.stderr)

    if trim_dur > 150.0:
        print(
            f"::warning::Walkthrough duration {trim_dur:.1f}s exceeds 150s (likely VM stall); requesting retry",
            file=sys.stderr,
        )
        return 2

    p_offset = None
    if meta and isinstance(meta.get("start_epoch"), (int, float)) and isinstance(meta.get("paused_epoch"), (int, float)):
        p_offset = float(meta["paused_epoch"]) - float(meta["start_epoch"])

    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)

    def encode_output(strategy: str) -> None:
        if strategy == "input_seek":
            cmd = [
                "ffmpeg",
                "-y",
                "-hide_banner",
                "-loglevel",
                "warning",
                "-ss",
                f"{start_t:.3f}",
                "-i",
                args.input,
                "-t",
                f"{trim_dur:.3f}",
                "-an",
                "-vf",
                "fps=30,scale=trunc(iw/2)*2:trunc(ih/2)*2",
                "-c:v",
                "libx264",
                "-preset",
                "medium",
                "-crf",
                "18",
                "-pix_fmt",
                "yuv420p",
                "-movflags",
                "+faststart",
                args.output,
            ]
        else:
            cmd = [
                "ffmpeg",
                "-y",
                "-hide_banner",
                "-loglevel",
                "warning",
                "-ss",
                f"{start_t:.3f}",
                "-i",
                args.input,
                "-t",
                f"{trim_dur:.3f}",
                "-an",
                "-fps_mode",
                "cfr",
                "-r",
                "30",
                "-vf",
                "scale=trunc(iw/2)*2:trunc(ih/2)*2",
                "-c:v",
                "libx264",
                "-preset",
                "medium",
                "-crf",
                "18",
                "-pix_fmt",
                "yuv420p",
                "-movflags",
                "+faststart",
                args.output,
            ]
        subprocess.run(cmd, check=True)

    encode_output("input_seek")
    encoded_dur = probe_duration(args.output)

    # Verify BOTH paused-state frames AND ViewerView presence on the FINAL encoded MP4.
    if os.path.isfile(paused_png):
        fp_start = max(0.0, (p_offset - 3.0) if p_offset is not None else 0.0)
        fp_end = min(encoded_dur, (p_offset + 14.0) if p_offset is not None else encoded_dur)
        final_matched_5fps, final_max_amber = count_paused_frames(args.output, fp_start, fp_end)
        print(
            f"Final MP4 paused-state check (input_seek) [{fp_start:.1f}s..{fp_end:.1f}s]: {final_matched_5fps} frames at 5fps (~{final_matched_5fps / 5.0:.1f}s), max_amber={final_max_amber}",
            file=sys.stderr,
        )
        if final_matched_5fps < 12:
            print("::warning::input_seek output dropped paused frames; retrying encode with -fps_mode cfr -r 30", file=sys.stderr)
            encode_output("fps_mode_cfr")
            encoded_dur = probe_duration(args.output)
            fp_end = min(encoded_dur, (p_offset + 14.0) if p_offset is not None else encoded_dur)
            final_matched_5fps, final_max_amber = count_paused_frames(args.output, fp_start, fp_end)
            print(
                f"Final MP4 paused-state check (fps_mode_cfr) [{fp_start:.1f}s..{fp_end:.1f}s]: {final_matched_5fps} frames at 5fps (~{final_matched_5fps / 5.0:.1f}s), max_amber={final_max_amber}",
                file=sys.stderr,
            )
        if final_matched_5fps < 12:
            print(
                f"::warning::Final MP4 paused audio state only visible for {final_matched_5fps / 5.0:.1f}s (<2.4s); deleting output and requesting retry",
                file=sys.stderr,
            )
            if os.path.exists(args.output):
                os.remove(args.output)
            return 2

    v_start = max(0.0, encoded_dur - 35.0)
    viewer_2fps = count_viewer_frames(args.output, v_start, encoded_dur)
    print(
        f"Final MP4 viewer-state check [{v_start:.1f}s..{encoded_dur:.1f}s]: {viewer_2fps} frames at 2fps (~{viewer_2fps / 2.0:.1f}s)",
        file=sys.stderr,
    )
    if viewer_2fps < 6:
        print(
            f"::warning::Final MP4 ViewerView only visible for {viewer_2fps / 2.0:.1f}s (<3.0s); deleting output and requesting retry",
            file=sys.stderr,
        )
        if os.path.exists(args.output):
            os.remove(args.output)
        return 2

    worst_freeze = max_mid_freeze_seconds(args.output, encoded_dur)
    print(f"Final MP4 max mid-video freeze: {worst_freeze:.2f}s", file=sys.stderr)
    if worst_freeze >= 7.5:
        print(
            f"::warning::Final MP4 has a {worst_freeze:.2f}s mid-video VFR stall (>=7.5s); deleting output and requesting retry",
            file=sys.stderr,
        )
        if os.path.exists(args.output):
            os.remove(args.output)
        return 2

    info = subprocess.check_output(
        [
            "ffprobe",
            "-v",
            "error",
            "-show_entries",
            "stream=codec_name,width,height,r_frame_rate,pix_fmt,duration:format=duration,size",
            "-of",
            "json",
            args.output,
        ],
        text=True,
    )
    print(info)
    return 0


if __name__ == "__main__":
    sys.exit(main())
