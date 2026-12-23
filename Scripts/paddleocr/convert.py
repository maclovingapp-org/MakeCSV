"""ONNX -> PyTorch (onnx2torch) -> Core ML ML Program, fp16, flexible spatial sizes."""
import sys, onnx, torch, numpy as np, coremltools as ct, onnx2torch
M = sys.argv[1]
def convert(name, example, shape, out):
    model = onnx2torch.convert(onnx.load(f"{M}/{name}/fixed.onnx")).eval()
    with torch.no_grad():
        traced = torch.jit.trace(model, example)
    ml = ct.convert(traced, inputs=[ct.TensorType(name="x", shape=shape)], outputs=[ct.TensorType(name="y")],
                    minimum_deployment_target=ct.target.macOS15, compute_precision=ct.precision.FLOAT16,
                    convert_to="mlprogram")
    ml.short_description = f"PaddleOCR PP-OCRv6_small_{name} (Apache-2.0), converted for MakeCSV"
    ml.save(out)
    print("saved", out)
convert("det", torch.rand(1, 3, 736, 736),
        ct.Shape((1, 3, ct.RangeDim(32, 4000, default=736), ct.RangeDim(32, 4000, default=736))), f"{M}/PaddleDet.mlpackage")
convert("rec", torch.rand(1, 3, 48, 320),
        ct.Shape((1, 3, 48, ct.RangeDim(16, 3200, default=320))), f"{M}/PaddleRec.mlpackage")
