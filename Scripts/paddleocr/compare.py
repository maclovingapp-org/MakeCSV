"""Checks the Core ML conversion against ONNX Runtime on one image: boxes, recognized text and timing."""
import sys, time
import coremltools as ct

image_path = sys.argv[1]
sys.argv = ["ref", "models", image_path]
import ref
from PIL import Image

cdet = ct.models.MLModel("models/PaddleDet.mlpackage", compute_units=ct.ComputeUnit.ALL)
crec = {w: ct.models.MLModel("models/PaddleRec.mlpackage", compute_units=ct.ComputeUnit.ALL, function_name=f"w{w}") for w in ref.WIDTHS}


class Wrap:
    def __init__(self, m): self.m = m
    def run(self, _, feeds):
        m = self.m[feeds["x"].shape[3]] if isinstance(self.m, dict) else self.m
        return [m.predict({"x": feeds["x"]})["y"]]


img = Image.open(image_path)
t = time.time()
base_boxes = ref.detect(img)
base = [ref.recognize(img.crop(tuple(int(v) for v in b)))[0] for b in base_boxes]
t1 = time.time() - t

ref.det, ref.rec = Wrap(cdet), Wrap(crec)
ref.detect(img)  # warm-up
t = time.time(); cm_boxes = ref.detect(img); t2d = time.time() - t
# Recognition on the ONNX boxes, so text differences come from the recognizer only.
t = time.time(); cm = [ref.recognize(img.crop(tuple(int(v) for v in b)))[0] for b in base_boxes]; t2 = time.time() - t

print(f"boxes onnx {len(base_boxes)} coreml {len(cm_boxes)}; onnx total {t1:.2f}s, coreml det {t2d:.2f}s rec {t2:.2f}s")
diff = [(a, b) for a, b in zip(base, cm) if a != b]
print(f"recognized lines {len(base)}, differing {len(diff)}")
for a, b in diff[:20]:
    print("  ", repr(a), "->", repr(b))
