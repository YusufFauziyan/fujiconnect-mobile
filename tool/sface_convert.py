"""Converts SFace (Apache-2.0, OpenCV Zoo: models/face_recognition_sface) to the app's Core ML face
embedding model, used to tell people apart in the Photos "People" filter.

Usage (a venv with torch, coremltools >= 8, onnx, onnx2torch, onnxruntime):
  curl -LO https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_recognition_sface/face_recognition_sface_2021dec.onnx
  python tool/sface_convert.py face_recognition_sface_2021dec.onnx SFace.mlpackage
  xcrun coremlcompiler compile SFace.mlpackage assets/models/

Model contract (matched by FaceIndex in ios/Runner/AppDelegate.swift):
  input  "data"      (1, 3, 112, 112) float32: BGR 0..255, face aligned to the ArcFace 5-point template
  output "embedding" (1, 128) float32: compare L2-normalised vectors by cosine similarity
"""
import sys, numpy as np, torch, onnx, onnxruntime as ort, coremltools as ct
from onnx2torch import convert
src, out = sys.argv[1], sys.argv[2]
model = convert(onnx.load(src)).eval()
x = torch.rand(1, 3, 112, 112) * 255
with torch.no_grad():
    tr = torch.jit.trace(model, x)
ref = ort.InferenceSession(src).run(None, {"data": x.numpy()})[0]
m = ct.convert(tr, inputs=[ct.TensorType(name="data", shape=x.shape)], outputs=[ct.TensorType(name="embedding")],
               convert_to="mlprogram", compute_precision=ct.precision.FLOAT16, minimum_deployment_target=ct.target.iOS15)
m.short_description = "SFace face embedding (Apache-2.0, OpenCV Zoo). input: aligned 112x112 BGR 0..255; output 128-d"
# 8-bit weights: 18 MB -> 9 MB (needs iOS 16). Embeddings match FP16 at cosine ~0.997 and
# tool/faces_check.sh gave the same groups on the three test folders.
import coremltools.optimize.coreml as cto
m = cto.linear_quantize_weights(m, cto.OptimizationConfig(
    global_config=cto.OpLinearQuantizerConfig(mode="linear_symmetric", weight_threshold=512)))
m.save(out)
got = ct.models.MLModel(out).predict({"data": x.numpy()})["embedding"]
n = lambda v: v / np.linalg.norm(v)
print("cosine vs onnx:", float(n(got[0]) @ n(ref[0])))
