#!/usr/bin/env python3
"""Two visible image objects share one texture; preflight must inspect the scene."""
import base64
import importlib.util
import json
from pathlib import Path
import sys

sys.dont_write_bytecode = True
from make_render_scene import png

spec = importlib.util.spec_from_file_location("pkg", Path(__file__).with_name("make_test_pkg.py"))
pkg = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pkg)
target = Path(sys.argv[1])
target.mkdir(parents=True, exist_ok=True)
scene = {"general": {"orthogonalprojection": {"width": 100, "height": 80}, "clearcolor": "0 0 0"},
         "objects": [{"image": "models/layer.json", "origin": f"{x} 40 0", "size": "50 80"} for x in (25, 75)]}
entries = [("scene.json", json.dumps(scene).encode()),
           ("models/layer.json", json.dumps({"material": "materials/layer.json"}).encode()),
           ("materials/layer.json", json.dumps({"passes": [{"shader": "genericimage4", "blending": "translucent", "textures": ["shared"]}]}).encode()),
           ("materials/shared.tex", pkg.build_tex(64, 64))]
(target / "scene.pkg").write_bytes(pkg.build_pkg(entries))
single = {
    "general": {"orthogonalprojection": {"width": 64, "height": 64}, "clearcolor": "1 0 0"},
    "objects": [{"image": "models/layer.json", "origin": "32 32 0", "size": "64 64"}],
}
(target / "single.pkg").write_bytes(pkg.build_pkg([
    ("scene.json", json.dumps(single).encode()), *entries[1:3],
    ("materials/shared.png", png((0, 255, 0, 0))),
]))
single["objects"][0]["angles"] = "1 0 0"
(target / "unsupported.pkg").write_bytes(pkg.build_pkg([("scene.json", json.dumps(single).encode()), *entries[1:]]))
(target / "project.json").write_text(json.dumps({"title": "测试场景", "preview": "preview.gif"}))
(target / "preview.gif").write_bytes(base64.b64decode("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"))
if "--bank" in sys.argv[2:]:
    # The scene uses only shared.tex. Other assets must remain available when
    # the file browser or a full export is requested.
    bank = target / "bank"
    bank.mkdir()
    extra = [(f"materials/alternate_{i}.tex", pkg.build_tex(16, 16)) for i in range(8)]
    (bank / "scene.pkg").write_bytes(pkg.build_pkg(entries + extra))
    (bank / "project.json").write_text(json.dumps({"title": "测试图组", "type": "scene", "preview": "preview.gif"}))
    (bank / "preview.gif").write_bytes((target / "preview.gif").read_bytes())
print(target / "scene.pkg")
