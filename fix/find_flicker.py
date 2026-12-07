#!/usr/bin/env python3
"""Find single-frame flicker in a screen recording (e.g. from `adb shell screenrecord`).

    python3 find_flicker.py snoozy.mp4 [--dump DIR]

A flicker frame looks very different from BOTH of its neighbours while the
neighbours look like each other (Snoopy vanishes for a frame and comes back).
Normal animation changes gradually, so it doesn't trip this.
Needs ffmpeg on PATH and numpy (pip install numpy).
"""
import argparse, os, subprocess, sys
import numpy as np

W, H = 320, 180  # analyse a downscaled grey copy; plenty for a "did Snoopy vanish" test


def frames(path):
    cmd = ['ffmpeg', '-v', 'error', '-i', path, '-vf', f'scale={W}:{H},format=gray',
           '-vsync', 'passthrough', '-f', 'rawvideo', '-']
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    n = W * H
    while True:
        buf = p.stdout.read(n)
        if len(buf) < n:
            break
        yield np.frombuffer(buf, np.uint8).astype(np.int16)
    p.wait()


def fps_of(path):
    out = subprocess.run(['ffprobe', '-v', 'error', '-select_streams', 'v', '-show_entries',
                          'stream=avg_frame_rate', '-of', 'csv=p=0', path], capture_output=True, text=True).stdout.strip()
    try:
        a, b = out.split('/'); return float(a) / float(b)
    except Exception:
        return 0.0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('video')
    ap.add_argument('--dump', help='write PNGs of each flicker (prev/flicker/next) into this dir')
    ap.add_argument('--ratio', type=float, default=4.0, help='how much bigger the spike must be than prev<->next')
    ap.add_argument('--min', type=float, default=0.002, help='min fraction of pixels changed to count as a spike')
    ap.add_argument('--thresh', type=int, default=40, help='grey-level change (0-255) that counts as a changed pixel')
    a = ap.parse_args()

    fs = list(frames(a.video))
    if len(fs) < 3:
        sys.exit('could not decode frames (is ffmpeg installed?)')
    fps = fps_of(a.video) or 30.0
    hits = []
    for i in range(1, len(fs) - 1):
        p, c, n = fs[i - 1], fs[i], fs[i + 1]
        # fraction of pixels that changed noticeably (independent of how big Snoopy is on screen)
        d_pc = (np.abs(c - p) > a.thresh).mean(); d_cn = (np.abs(n - c) > a.thresh).mean()
        d_pn = (np.abs(n - p) > a.thresh).mean()
        spike = min(d_pc, d_cn)
        if spike > a.min and spike > a.ratio * max(d_pn, 0.0005):
            hits.append((i, spike, d_pn))
    print(f'{len(fs)} frames (~{fps:.1f} fps), {len(hits)} flicker frame(s)')
    for i, s, base in hits:
        print(f'  frame {i:6d}  t={i / fps:8.2f}s  changed={s * 100:5.2f}%  neighbours-changed={base * 100:5.2f}%')
    if len(hits) > 1:
        gaps = np.diff([h[0] / fps for h in hits])
        print(f'interval between flickers: median {np.median(gaps):.2f}s, min {gaps.min():.2f}s, max {gaps.max():.2f}s')
    if a.dump and hits:
        os.makedirs(a.dump, exist_ok=True)
        for i, _, _ in hits[:20]:
            t = (i - 1) / fps
            subprocess.run(['ffmpeg', '-v', 'error', '-y', '-ss', f'{t:.3f}', '-i', a.video, '-frames:v', '3',
                            os.path.join(a.dump, f'flicker_{i:06d}_%d.png')])
        print('wrote', a.dump)


if __name__ == '__main__':
    main()
