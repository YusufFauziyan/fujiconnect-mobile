"""Converts MI-GAN 512 Places2 (MIT, Picsart AI Research, github.com/Picsart-AI-Research/MI-GAN)
to the app's Core ML eraser model.

Usage (any venv with torch + coremltools >= 8):
  git clone https://github.com/Picsart-AI-Research/MI-GAN
  # migan_512_places2.pt from the repo README's Google Drive folder
  python tool/migan_convert.py MI-GAN migan_512_places2.pt MIGAN.mlpackage
  xcrun coremlcompiler compile MIGAN.mlpackage assets/models/

Model contract (matched by Pipeline.erase in ios/Runner/AppDelegate.swift):
  input  (1, 4, 512, 512) float32: [keep - 0.5, rgb * keep], rgb in -1..1, keep = 1 known / 0 hole
  output (1, 3, 512, 512) float32: rgb in -1..1
"""
import sys, importlib.util, torch, numpy as np, coremltools as ct
repo, pt, out = sys.argv[1], sys.argv[2], sys.argv[3]
spec = importlib.util.spec_from_file_location("migan_inference", f"{repo}/lib/model_zoo/migan_inference.py")
mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
g = mod.Generator(resolution=512)
g.load_state_dict(torch.load(pt, map_location="cpu", weights_only=True)); g.eval()
x = torch.randn(1, 4, 512, 512)
with torch.no_grad():
    tr = torch.jit.trace(g, x); ref = g(x).numpy()
m = ct.convert(tr, inputs=[ct.TensorType(name="input", shape=x.shape)], outputs=[ct.TensorType(name="output")],
               convert_to="mlprogram", compute_precision=ct.precision.FLOAT16, minimum_deployment_target=ct.target.iOS15)
m.short_description = "MI-GAN 512 Places2 inpainting (MIT, Picsart AI Research). input: [mask-0.5, rgb*mask] in -1..1; output rgb -1..1"
m.save(out)
got = ct.models.MLModel(out).predict({"input": x.numpy()})["output"]
print("max abs diff vs torch:", float(np.abs(got - ref).max()), "mean:", float(np.abs(got - ref).mean()))
