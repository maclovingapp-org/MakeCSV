# PaddleOCR models

MakeCSV bundles PaddleOCR **PP-OCRv6 small** (PaddleOCR 3.7.0, Apache-2.0), converted to Core ML, in
`Packages/MakeCSVKit/Sources/MakeCSVKit/Resources/PaddleOCR/`:

- `PaddleDet.mlmodelc`: DB text detection, any input size (multiples of 32).
- `PaddleRec.mlmodelc`: CTC recognition, one function per input width (`w80` … `w2560`), weights shared. Tracing bakes
  the width into reshapes, so each width is its own function; lines are right-padded to the next width.
- `characters.json`: the recognizer's 18,708 characters (index 0 is the CTC blank, a space follows the list).

## Rebuilding

The official ONNX exports come from Hugging Face (`PaddlePaddle/PP-OCRv6_small_det_onnx`,
`PaddlePaddle/PP-OCRv6_small_rec_onnx`). In a Python 3.12 venv with `coremltools onnx onnx2torch onnxruntime
torch==2.7.0 torchvision==0.22.0 numpy pillow pyyaml scipy`, with the downloads in `models/det` and `models/rec`:

```
python fixpad.py models/det models/rec      # SAME_UPPER padding (stride 1) as explicit pads; onnx2torch lacks it
python convert.py models                    # PaddleDet.mlpackage (fp16, flexible size)
python convert_rec.py models                # PaddleRec.mlpackage (fp16, multifunction)
python compare.py <image>                   # Core ML against ONNX Runtime on one image (needs ref.py)
xcrun coremlcompiler compile models/PaddleDet.mlpackage <Resources/PaddleOCR>
xcrun coremlcompiler compile models/PaddleRec.mlpackage <Resources/PaddleOCR>
```

`convert.py` also writes a recognizer, which `convert_rec.py` replaces. On the HubSpot fixture, Core ML (fp16) and
ONNX Runtime (fp32) read every data cell the same; they differ only on the count of dots in some ellipses and on
avatar glyphs.
