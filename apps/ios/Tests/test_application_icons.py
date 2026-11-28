"""Validate child-owned icon declarations and the shared template style."""
from pathlib import Path
import hashlib
import json
import re
import unittest
import xml.etree.ElementTree as ET

APP = Path(__file__).resolve().parents[1] / "Hako"



class ApplicationIconTests(unittest.TestCase):
    def test_all_home_modules_own_a_distinct_icon(self):
        modules = list((APP / "Features").glob("*/*ApplicationModule.swift"))
        names, artwork = set(), set()
        for module in modules:
            source = module.read_text(encoding="utf-8")
            match = re.search(r'icon: \.asset\("([^"\n]+)"\)', source)
            if not match:
                continue
            with self.subTest(module=module.name):
                name = match.group(1)
                self.assertNotIn(name, names)
                names.add(name)
                folders = list(module.parent.glob(f"*.xcassets/{name}.imageset"))
                self.assertEqual(len(folders), 1)
                svg_path = folders[0] / "icon.svg"
                self.assertTrue(svg_path.is_file())
                artwork.add(hashlib.sha256(svg_path.read_bytes()).hexdigest())
                svg = ET.parse(svg_path).getroot()
                for key, value in {"viewBox": "0 0 32 32", "width": "32", "height": "32", "stroke-width": "2",
                                   "stroke-linecap": "round", "stroke-linejoin": "round"}.items():
                    self.assertEqual(svg.attrib[key], value)
                for element in svg.iter():
                    self.assertIn(element.tag.rsplit("}", 1)[-1], {"svg", "path", "circle", "rect"})
                    for key in ["fill", "stroke"]:
                        if key in element.attrib:
                            self.assertIn(element.attrib[key], {"none", "#000000"})
        self.assertEqual(len(names), 13)
        self.assertFalse(list((APP / "Features").glob("*/*.application.json")))
        self.assertFalse(list((APP / "Features").glob("*/*.credentials.json")))
        self.assertEqual(len(artwork), 13, "No two child icons may reuse the same artwork")

    def test_shell_uses_one_renderer_without_child_specific_icons(self):
        for name in ["App/HakoApp.swift", "App/Settings/HakoApplicationOrderView.swift", "Shared/Navigation/HakoPinRegistry.swift"]:
            source = (APP / name).read_text(encoding="utf-8")
            self.assertIn("HakoApplicationIcon(", source)
            self.assertNotIn("QinglongLogo", source)
            self.assertNotIn("app.imageAsset", source)
            self.assertNotIn("app.symbol", source)
        renderer = (APP / "Shared/UI/HakoApplicationIcon.swift").read_text(encoding="utf-8")
        self.assertIn(".renderingMode(.template)", renderer)
        self.assertIn('Image(systemName: "square.dashed")', renderer)
        self.assertNotIn("colorScheme", renderer, "Template tint must inherit dynamic foreground style")
        self.assertIn("UIImage(named: name)", renderer)
        self.assertNotIn("contentsOfFile:", renderer)
        self.assertNotIn("Template@3x", renderer)

    def test_catalog_entries_keep_original_template_svg(self):
        folders = list((APP / "Features").glob("*/*.xcassets/*.imageset"))
        icons = [folder for folder in folders if (folder / "icon.svg").is_file()]
        self.assertEqual(len(icons), 13)
        for folder in icons:
            with self.subTest(asset=folder.name):
                contents = json.loads((folder / "Contents.json").read_text(encoding="utf-8"))
                self.assertEqual(contents["images"], [{"filename": "icon.svg", "idiom": "universal"}])
                self.assertEqual(contents["properties"]["template-rendering-intent"], "template")
                self.assertTrue(contents["properties"]["preserves-vector-representation"])
                self.assertEqual({p.name for p in folder.iterdir()}, {"Contents.json", "icon.svg"})
        self.assertFalse(list((APP / "Features").glob("*/Icons/*Template@3x.png")))


if __name__ == "__main__":
    unittest.main()
