import json
import sys

with open(sys.argv[1], encoding="utf-8") as file:
    devices = json.load(file)["devices"]
candidates = [device for runtime, entries in devices.items() if ".iOS-" in runtime
              for device in entries if device.get("isAvailable") and device["name"].startswith("iPhone")]
if not candidates:
    raise SystemExit("No available iPhone simulator; inspect the runner image before changing SDK settings")
print("SIMULATOR_ID=" + candidates[0]["udid"])
