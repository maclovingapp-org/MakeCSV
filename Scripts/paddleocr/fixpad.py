"""Replace SAME_UPPER auto_pad (stride 1 only) with the equivalent explicit pads; writes fixed.onnx."""
import sys, onnx
from onnx import helper
for m in sys.argv[1:]:
    model = onnx.load(f"{m}/inference.onnx")
    for n in model.graph.node:
        attrs = {a.name: a for a in n.attribute}
        if "auto_pad" in attrs and helper.get_attribute_value(attrs["auto_pad"]) == b"SAME_UPPER":
            k = helper.get_attribute_value(attrs["kernel_shape"])
            s = helper.get_attribute_value(attrs["strides"])
            assert all(v == 1 for v in s), n.name
            begin = [(kk - 1) // 2 for kk in k]
            end = [(kk - 1) - b for kk, b in zip(k, begin)]
            n.attribute.remove(attrs["auto_pad"])
            n.attribute.append(helper.make_attribute("pads", begin + end))
    onnx.checker.check_model(model)
    onnx.save(model, f"{m}/fixed.onnx")
    print("fixed", m)
