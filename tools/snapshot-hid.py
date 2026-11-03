import json
import re
import subprocess
from pathlib import Path

raw = subprocess.check_output(["ioreg", "-r", "-c", "IOHIDDevice", "-l", "-w", "0"], text=True)
devices = []
for block in re.split(r"(?m)^\+-o ", raw):
    properties = block.split("\n  | }", 1)[0]
    if not re.search(r'"Product" = "AB Shutter3"', properties):
        continue
    device = {}
    for key in ["Product", "VendorID", "ProductID", "Transport", "PrimaryUsagePage", "PrimaryUsage", "ReportDescriptor"]:
        match = re.search(r'"' + key + r'" = (.*)', properties)
        if match:
            device[key] = match.group(1)
    devices.append(device)
destination = Path(__file__).resolve().parent.parent / "diagnostics/device-snapshot.json"
destination.write_text(json.dumps(devices, ensure_ascii=False, indent=2) + "\n")
print(destination.read_text())
