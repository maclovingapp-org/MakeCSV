"""Reference PP-OCRv6 small pipeline with ONNX Runtime: DB detection + CTC recognition."""
import sys, numpy as np, yaml, onnxruntime as ort
from PIL import Image
M = sys.argv[1]
det = ort.InferenceSession(f"{M}/det/inference.onnx")
rec = ort.InferenceSession(f"{M}/rec/inference.onnx")
WIDTHS = [80, 160, 320, 640, 1280, 2560]
chars = ["<blank>"] + yaml.safe_load(open(f"{M}/rec/inference.yml"))["PostProcess"]["character_dict"] + [" "]

def detect(img, limit=1920):
    w, h = img.size
    s = min(1.0, limit / max(w, h))
    nw, nh = max(32, round(w * s / 32) * 32), max(32, round(h * s / 32) * 32)
    x = np.asarray(img.convert("RGB").resize((nw, nh), Image.BILINEAR), dtype=np.float32)[:, :, ::-1] / 255.0  # BGR
    x = (x - [0.485, 0.456, 0.406]) / [0.229, 0.224, 0.225]
    p = det.run(None, {"x": x.transpose(2, 0, 1)[None].astype(np.float32)})[0][0, 0]
    mask = p > 0.2
    # connected components -> boxes (axis aligned; screenshots are not rotated)
    from scipy import ndimage
    lab, n = ndimage.label(mask)
    boxes = []
    for i, sl in enumerate(ndimage.find_objects(lab)):
        ys, xs = sl
        score = p[sl][lab[sl] == i + 1].mean()
        if score < 0.45: continue
        bw, bh = xs.stop - xs.start, ys.stop - ys.start
        d = 1.4 * bw * bh / (2 * (bw + bh))  # unclip
        x0, y0, x1, y1 = xs.start - d, ys.start - d, xs.stop + d, ys.stop + d
        boxes.append((max(0, x0 * w / nw), max(0, y0 * h / nh), min(w, x1 * w / nw), min(h, y1 * h / nh)))
    return sorted(boxes, key=lambda b: (round(b[1] / 10), b[0]))

def recognize(crop):
    w, h = crop.size
    nw = max(16, min(WIDTHS[-1], int(np.ceil(48 * w / h))))
    x = np.asarray(crop.convert("RGB").resize((nw, 48), Image.BILINEAR), dtype=np.float32)[:, :, ::-1] / 255.0
    x = (x - 0.5) / 0.5
    bucket = next(b for b in WIDTHS if b >= nw)
    x = np.pad(x, ((0, 0), (0, bucket - nw), (0, 0)))  # right-pad with 0 after normalizing, as PaddleOCR batches do
    y = rec.run(None, {"x": x.transpose(2, 0, 1)[None].astype(np.float32)})[0][0]
    idx, prob = y.argmax(1), y.max(1)
    out, conf, last = [], [], -1
    for t, (i, pr) in enumerate(zip(idx, prob)):
        if i != last and i != 0: out.append(chars[i]); conf.append(pr)
        last = i
    return "".join(out), float(np.mean(conf)) if conf else 0.0

if __name__ == "__main__":
    img = Image.open(sys.argv[2])
    for b in detect(img):
        t, c = recognize(img.crop(tuple(int(v) for v in b)))
        print(f"{c:.2f}  {[int(v) for v in b]}  {t}")
