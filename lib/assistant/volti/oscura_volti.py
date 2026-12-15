"""Oscura i volti di uno spezzone video, fotogramma per fotogramma, e tiene l'audio originale.

Lo avvia Assistant::FaceBlur (lib/assistant/face_blur.rb), che controlla la ricetta di Claude e passa qui, su stdin,
solo valori già verificati: gli argomenti di ffmpeg per leggere il file, i tempi, la misura dei fotogrammi, il file
da scrivere, le zone da escludere e gli ovali da aggiungere a mano. Risponde su stdout con un JSON di riepilogo.

Come funziona:
1. primo passaggio: legge i fotogrammi e cerca i volti con YuNet (OpenCV), su un'immagine ingrandita fino a 1920
   pixel di lato, così si trovano anche quelli piccoli in fondo alla scena;
2. scarta i volti che cadono nelle zone escluse (per esempio i volti dipinti dei quadri);
3. ricuce le tracce: se un volto sparisce e ricompare vicino entro 2 secondi, nei fotogrammi in mezzo il suo ovale
   si ricostruisce per interpolazione (un volto girato o mosso per un attimo resta coperto);
4. ogni ovale resta acceso anche per HOLD fotogrammi prima e dopo, contro lo sfarfallio;
5. secondo passaggio: rilegge i fotogrammi e, per ogni volto, sfoca un piccolo ovale dagli occhi al mento con i bordi
   sfumati (la regola «il meno visibile possibile»), più gli ovali aggiunti a mano; poi scrive il video con l'audio.
"""
import json
import subprocess
import sys

import cv2
import numpy as np

HOLD = 8              # fotogrammi (a 30 al secondo): un ovale resta acceso un quarto di secondo prima e dopo
BRIDGE = 60           # fotogrammi: entro 2 secondi un volto che ricompare vicino è lo stesso, e il buco si ricostruisce
THRESHOLD = 0.4       # bassa apposta: meglio un ovale in più che un volto scoperto
DETECT_SIDE = 1920    # lato lungo dell'immagine su cui si cercano i volti
MAX_UPSCALE = 2.5
SIGMAS = np.array([2, 3, 4, 6, 8, 11, 15, 20, 27, 36, 48])  # sfocature disponibili, scelte in base alla grandezza del volto


def frames(cfg):
    """I fotogrammi dello spezzone, già raddrizzati, a 30 al secondo e della misura indicata (BGR)."""
    w, h = cfg["width"], cfg["height"]
    cmd = [cfg["ffmpeg"], "-hide_banner", "-loglevel", "error", "-nostdin", "-ss", str(cfg["from"]), "-t",
           str(cfg["duration"]), *cfg["input"], "-an", "-vf", f"fps={cfg['fps']},scale={w}:{h},setsar=1",
           "-f", "rawvideo", "-pix_fmt", "bgr24", "pipe:1"]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    size = w * h * 3
    try:
        while True:
            data = proc.stdout.read(size)
            if len(data) < size:
                break
            yield np.frombuffer(data, np.uint8).reshape(h, w, 3)
    finally:
        proc.stdout.close()
        proc.wait()


def inside(cx, cy, zone, t):
    return zone["from"] <= t <= zone["to"] and zone["x"] <= cx <= zone["x"] + zone["w"] and zone["y"] <= cy <= zone["y"] + zone["h"]


def detect(cfg):
    """Primo passaggio: per ogni fotogramma, i volti trovati come array N×4 (x, y, larghezza, altezza)."""
    w, h = cfg["width"], cfg["height"]
    scale = min(MAX_UPSCALE, DETECT_SIDE / max(w, h))
    size = (int(round(w * scale)), int(round(h * scale)))
    detector = cv2.FaceDetectorYN.create(cfg["model"], "", size, THRESHOLD, 0.3, 5000)
    found = []
    for i, frame in enumerate(frames(cfg)):
        image = cv2.resize(frame, size, interpolation=cv2.INTER_CUBIC if scale > 1 else cv2.INTER_AREA)
        _, faces = detector.detect(image)
        boxes = [] if faces is None else [f[:4] / scale for f in faces]
        t = i / cfg["fps"]
        boxes = [b for b in boxes if not any(inside(b[0] + b[2] / 2, b[1] + b[3] / 2, z, t) for z in cfg["exclude"])]
        found.append(np.array(boxes, dtype=np.float32).reshape(-1, 4))
    return found


def bridge(found):
    """Ricostruisce i buchi: un volto che sparisce e ricompare vicino entro BRIDGE fotogrammi viene interpolato.
    Restituisce i volti per fotogramma (trovati + ricostruiti) e i buchi lunghi, da far controllare."""
    filled = [list(f) for f in found]
    gaps = []
    for i in range(len(found) - 1):
        current = found[i]
        if not len(current):
            continue
        centers = current[:, :2] + current[:, 2:] / 2
        pending = np.ones(len(current), bool)
        for j in range(i + 1, min(len(found), i + BRIDGE + 1)):
            if not pending.any():
                break
            other = found[j]
            if not len(other):
                continue
            others = other[:, :2] + other[:, 2:] / 2
            dist = np.linalg.norm(centers[:, None, :] - others[None, :, :], axis=2)
            limit = np.maximum(current[:, 2:3], other[None, :, 2]) * (0.6 + 0.02 * (j - i))
            match = (dist < limit) & pending[:, None]
            for a in np.where(match.any(axis=1))[0]:
                b = int(np.argmin(np.where(match[a], dist[a], np.inf)))
                pending[a] = False
                if j - i > 1:
                    for k in range(i + 1, j):
                        r = (k - i) / (j - i)
                        filled[k].append(current[a] * (1 - r) + other[b] * r)
                    if j - i > 2 * HOLD:
                        gaps.append((i + 1, j - 1))
    return [np.array(f, dtype=np.float32).reshape(-1, 4) for f in filled], gaps


def ovals(boxes):
    """Dagli riquadri di YuNet (fronte–mento) agli ovali dagli occhi al mento: centro, semiassi, sfocatura."""
    out = []
    for x, y, w, h in boxes:
        out.append((x + w / 2, y + h * 0.56, w * 0.55, h * 0.56, max(2.0, w * 0.25)))
    return out


def blur(frame, items):
    """Sfoca gli ovali: per ogni intensità usata, una maschera dai bordi morbidi; la sfocatura si calcola solo
    attorno ai gruppi di ovali (componenti connesse della maschera), non su tutto il fotogramma."""
    if not items:
        return frame
    h, w = frame.shape[:2]
    result = frame.copy()
    groups = {}
    for cx, cy, rx, ry, sigma in items:
        level = SIGMAS[np.argmin(np.abs(SIGMAS - sigma))]
        groups.setdefault(float(level), []).append((cx, cy, rx, ry))
    for level, group in sorted(groups.items()):
        mask = np.zeros((h, w), np.uint8)
        for cx, cy, rx, ry in group:
            cv2.ellipse(mask, (int(round(cx)), int(round(cy))), (max(1, int(round(rx))), max(1, int(round(ry)))),
                        0, 0, 360, 255, -1, lineType=cv2.LINE_AA)
        feather = max(1.5, level * 0.45)
        margin = int(3 * (level + feather)) + 2
        count, _, stats, _ = cv2.connectedComponentsWithStats(mask, connectivity=8)
        for x, y, bw, bh, _area in stats[1:count]:
            x0, y0 = max(0, x - margin), max(0, y - margin)
            x1, y1 = min(w, x + bw + margin), min(h, y + bh + margin)
            soft = cv2.GaussianBlur(mask[y0:y1, x0:x1].astype(np.float32) / 255, (0, 0), feather)[..., None]
            region = result[y0:y1, x0:x1]
            blurred = cv2.GaussianBlur(frame[y0:y1, x0:x1], (0, 0), level).astype(np.float32)
            result[y0:y1, x0:x1] = np.clip(blurred * soft + region.astype(np.float32) * (1 - soft), 0, 255).astype(np.uint8)
    return result


def main():
    cfg = json.load(sys.stdin)
    found = detect(cfg)
    if not found:
        raise SystemExit("Non riesco a leggere i fotogrammi dello spezzone.")
    filled, gaps = bridge(found)
    fps, n = cfg["fps"], len(found)
    w, h = cfg["width"], cfg["height"]

    # Per ogni fotogramma, gli ovali accesi: i volti dei fotogrammi vicini (±HOLD) e quelli aggiunti a mano.
    active = []
    for i in range(n):
        near = [b for j in range(max(0, i - HOLD), min(n, i + HOLD + 1)) for b in filled[j]]
        items = ovals(near)
        t = i / fps
        for a in cfg["add"]:
            if a["from"] <= t <= a["to"]:
                items.append((a["x"] + a["w"] / 2, a["y"] + a["h"] / 2, a["w"] / 2, a["h"] / 2, max(2.0, a["w"] * 0.25)))
        active.append(items)

    encoder = [cfg["ffmpeg"], "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
               "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", f"{w}x{h}", "-r", str(fps), "-i", "pipe:0"]
    if cfg["audio"]:
        encoder += ["-ss", str(cfg["from"]), "-t", str(cfg["duration"]), *cfg["input"], "-map", "0:v", "-map", "1:a:0",
                    "-c:a", "aac", "-b:a", "192k"]
    encoder += ["-c:v", "libx264", "-preset", "medium", "-crf", "17", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
                "-t", str(n / fps), "-f", "mp4", "file:" + cfg["output"]]
    proc = subprocess.Popen(encoder, stdin=subprocess.PIPE)
    for i, frame in enumerate(frames(cfg)):
        if i >= n:
            break
        proc.stdin.write(blur(frame, active[i]).tobytes())
    proc.stdin.close()
    if proc.wait() != 0:
        raise SystemExit("ffmpeg non è riuscito a scrivere il video oscurato.")

    per_second = [max((len(found[i]) for i in range(s, min(n, s + fps))), default=0) for s in range(0, n, fps)]
    print(json.dumps({
        "frames": n,
        "max_faces": max(len(f) for f in found),
        "faces_per_second": per_second,
        "frames_without_faces": sum(1 for f in found if not len(f)),
        "gaps": [[a / fps, b / fps] for a, b in gaps],
    }))


if __name__ == "__main__":
    main()
