import yeelight
import sys
import argparse

DEFAULT_IP = "192.168.0.139"

def main():
    parser = argparse.ArgumentParser(description="Control Yeelight device via LAN.")
    parser.add_argument("--ip", default=DEFAULT_IP, help=f"IP address of the Yeelight device (default: {DEFAULT_IP})")
    parser.add_argument("--on", action="store_true", help="Turn light ON")
    parser.add_argument("--off", action="store_true", help="Turn light OFF")
    parser.add_argument("--toggle", action="store_true", help="Toggle light state")
    parser.add_argument("--brightness", type=int, help="Set brightness (1-100)")
    parser.add_argument("--temp", type=int, help="Set color temperature (1700-6500)")
    
    # Animations
    parser.add_argument("--police", action="store_true", help="Police flashing effect")
    parser.add_argument("--rainbow", action="store_true", help="Rainbow breathing effect")
    
    # Monitor Light Bar Pro specific features (background light)
    parser.add_argument("--bg-on", action="store_true", help="Turn background light ON")
    parser.add_argument("--bg-off", action="store_true", help="Turn background light OFF")
    parser.add_argument("--bg-toggle", action="store_true", help="Toggle background light")
    parser.add_argument("--bg-brightness", type=int, help="Set background brightness (1-100)")
    parser.add_argument("--bg-color", nargs=3, type=int, metavar=('R', 'G', 'B'), help="Set background color (R G B)")

    args = parser.parse_args()

    if len(sys.argv) == 1:
        # Interactive mode
        print("Yeelight Control - Interactive Mode")
        ip = args.ip
        if not ip:
             ip = input("Enter Bulb IP: ")
        
        print(f"Controlling IP: {ip}")
        bulb = yeelight.Bulb(ip)
        while True:
            print("\nCommands:")
            print("1. Toggle Main Light")
            print("2. Toggle Background Light")
            print("3. Set Brightness")
            print("4. Set Temperature")
            print("5. Set Background Color (RGB)")
            print("q. Quit")
            choice = input("Select: ")
            
            try:
                if choice == '1':
                    bulb.toggle()
                    print("Toggled main light")
                elif choice == '2':
                    bulb.send_command("bg_toggle", [])
                    print("Toggled background light")
                elif choice == '3':
                    br = int(input("Brightness (1-100): "))
                    bulb.set_brightness(br)
                    print(f"Set brightness to {br}")
                elif choice == '4':
                    temp = int(input("Temp (1700-6500): "))
                    bulb.set_color_temp(temp)
                    print(f"Set temp to {temp}")
                elif choice == '5':
                    r = int(input("R: "))
                    g = int(input("G: "))
                    b = int(input("B: "))
                    rgb = r * 65536 + g * 256 + b
                    bulb.send_command("bg_set_rgb", [rgb, "smooth", 500])
                    print(f"Set bg color to RGB({r},{g},{b})")
                elif choice == 'q':
                    break
            except Exception as e:
                print(f"Error: {e}")
        return

    if not args.ip:
        print("Error: --ip is required for command line mode.")
        return

    try:
        bulb = yeelight.Bulb(args.ip)
        
        # Main Light Controls
        if args.toggle:
            bulb.toggle()
            print(f"Toggled light at {args.ip}")
        elif args.on:
            bulb.turn_on()
            print(f"Turned ON light at {args.ip}")
        elif args.off:
            bulb.turn_off()
            print(f"Turned OFF light at {args.ip}")

        if args.brightness:
            bulb.set_brightness(args.brightness)
            print(f"Set brightness to {args.brightness}")

        if args.temp:
            bulb.set_color_temp(args.temp)
            print(f"Set color temp to {args.temp}")

        # Background Light Controls
        if args.bg_toggle:
            bulb.send_command("bg_toggle", [])
            print("Toggled background light")
        elif args.bg_on:
            bulb.send_command("bg_set_power", ["on", "smooth", 500])
            print("Turned ON background light")
        elif args.bg_off:
            bulb.send_command("bg_set_power", ["off", "smooth", 500])
            print("Turned OFF background light")

        if args.bg_brightness:
            bulb.send_command("bg_set_bright", [args.bg_brightness, "smooth", 500])
            print(f"Set background brightness to {args.bg_brightness}")

        if args.bg_color:
            r, g, b = args.bg_color
            rgb_int = r * 65536 + g * 256 + b
            bulb.send_command("bg_set_rgb", [rgb_int, "smooth", 500])
            print(f"Set background color to RGB({r},{g},{b})")

    except Exception as e:
        print(f"Error: {e}")
        
    # Animations (loop until stopped)
    import time
    try:
        if args.police:
            print("Starting Police Effect (Ctrl+C to stop)...")
            while True:
                # Red
                bulb.send_command("bg_set_rgb", [0xFF0000, "smooth", 200])
                time.sleep(0.5)
                # Blue
                bulb.send_command("bg_set_rgb", [0x0000FF, "smooth", 200])
                time.sleep(0.5)
                
        elif args.rainbow:
            print("Starting Rainbow Effect (Ctrl+C to stop)...")
            colors = [0xFF0000, 0xFF7F00, 0xFFFF00, 0x00FF00, 0x0000FF, 0x4B0082, 0x9400D3]
            while True:
                for color in colors:
                    bulb.send_command("bg_set_rgb", [color, "smooth", 2000])
                    time.sleep(2)

    except KeyboardInterrupt:
        print("\nStopping animation...")

if __name__ == "__main__":
    main()
