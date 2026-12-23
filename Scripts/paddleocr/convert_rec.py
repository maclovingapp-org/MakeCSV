"""Recognition as one multifunction Core ML package: one function per fixed input width (w80 … w2560), sharing
weights. Tracing bakes the width into reshapes, so each width is traced on its own; inputs are right-padded to the
next width (PaddleOCR pads batches the same way)."""
import os, shutil, sys
import coremltools as ct
import onnx, onnx2torch, torch

M = sys.argv[1]
WIDTHS = [80, 160, 320, 640, 1280, 2560]
model = onnx2torch.convert(onnx.load(f"{M}/rec/fixed.onnx")).eval()
desc = ct.utils.MultiFunctionDescriptor()
parts = []
for w in WIDTHS:
    with torch.no_grad():
        traced = torch.jit.trace(model, torch.rand(1, 3, 48, w))
    ml = ct.convert(traced, inputs=[ct.TensorType(name="x", shape=(1, 3, 48, w))], outputs=[ct.TensorType(name="y")],
                    minimum_deployment_target=ct.target.macOS15, compute_precision=ct.precision.FLOAT16,
                    convert_to="mlprogram")
    path = f"{M}/rec_w{w}.mlpackage"
    ml.save(path)
    parts.append(path)
    desc.add_function(path, src_function_name="main", target_function_name=f"w{w}")
    print("traced", w)
desc.default_function_name = "w320"
out = f"{M}/PaddleRec.mlpackage"
shutil.rmtree(out, ignore_errors=True)
ct.utils.save_multifunction(desc, out)
for p in parts:
    shutil.rmtree(p)
print("saved", out)
