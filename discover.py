import yeelight
import sys

def discover():
    print("Searching for Yeelight devices on local network...")
    try:
        bulbs = yeelight.discover_bulbs(timeout=5)
        if not bulbs:
            print("No bulbs found. Ensure:")
            print("1. Your Yeelight device is powered on.")
            print("2. 'LAN Control' is ENABLED in the Yeelight app settings for the device.")
            print("3. Your computer and the Yeelight device are on the same local network.")
            return

        print(f"Found {len(bulbs)} devices:")
        for i, bulb in enumerate(bulbs):
            print(f"Device {i+1}:")
            print(f"  IP: {bulb['ip']}")
            print(f"  Port: {bulb['port']}")
            print(f"  Capabilities: {list(bulb['capabilities'].keys())}")
            
            if 'bg_power' in bulb['capabilities']:
                 print("  -> Likely Monitor Light Bar Pro (supports background light)")

    except Exception as e:
        print(f"Error during discovery: {e}")

if __name__ == "__main__":
    discover()
