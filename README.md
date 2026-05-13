# Tasmota Thunderstorm Protector

An autonomous, zero-dependency Berry script for Tasmota smart plugs that actively listens to real-time lightning strike data. When lightning hits within your configured safety radius, the script immediately shuts off your smart plug to protect attached electronics (e.g., computers, dishwashers, TVs) from power surges. It safely restores power 15 minutes after the storm passes.

## TL;DR

* **Zero external dependencies**: Runs natively on the Tasmota ESP32/ESP8685 device.
* **Smart Geofencing**: Only tracks lightning strikes within a localized bounding box.
* **Appliance-Aware**: Defers safety shutdowns if a high-load device (like a dishwasher) is actively running, gracefully cutting power only after it finishes.
* **Auto-Recovery**: Restores power exactly 15 minutes after the last nearby strike.
* **Manual Override**: Respects manual intervention during active storms.

## Bird's Eye View: How It Works

1. **MQTT Subscription:** The script subscribes directly to a public Blitzortung MQTT proxy (`blitzortung.ha.sed.pl`).
2. **Geofencing:** To avoid listening to global strikes, the script calculates a 10 km bounding box around your exact GPS coordinates, converts those to 3-character geohash grids, and only subscribes to those specific, highly-localized MQTT topics. This reduces incoming network traffic by over 95%.
3. **Distance Calculation:** As real-time strikes hit those topics, the script uses equirectangular approximation math to calculate the exact distance of the strike from your smart plug.
4. **Appliance-Aware Disconnect:** If the strike is $\le 10$ km, the script checks the real-time power consumption of the smart plug. 
   * If power is above the safe threshold (default 10 W), it flags the plug as active and waits. It continually monitors the load, and only after the appliance has been continuously idle for 60 seconds will it pull the plug.
   * If power is below the threshold, it shuts off immediately.
5. **Auto-Recovery:** The script starts a 15-minute countdown. Every new strike inside the danger zone resets this timer. Only after 15 minutes of silence does the plug automatically turn back on.
6. **Manual Override:** If you desperately need power during a storm, manually turning the plug ON via the Tasmota UI overrides the safety lock. The plug will stay on until the storm passes, after which the protection automatically rearms.

## Setup Instructions

### 1. Requirements
* A Tasmota device (e.g., smart plug) running firmware **v12+** with **Berry scripting support** (typically ESP32, ESP32-C3, or ESP8685 devices).
* The Tasmota device must be connected to Wi-Fi.

### 2. Configure MQTT
In the Tasmota Web UI, go to **Configuration -> Configure MQTT**:
* **Host:** `blitzortung.ha.sed.pl`
* **Port:** `1883`
* **Client:** `tasmota_%06X` (or any unique ID)
* **User/Password:** (Leave blank)

Click **Save**. The device will reboot.

### 3. Upload the Scripts
Upload `autoexec.be` and `thunderstorm.be` to the Tasmota file system:
1. Go to **Consoles -> Manage File System**.
2. Click the upload button (up arrow) and upload `thunderstorm.be`.
3. Upload `autoexec.be` (this ensures the script starts automatically on every boot).

### 4. Configure Your Coordinates
The script needs to know exactly where the plug is located in the world to calculate distances.

**How to get your coordinates:**
1. Open [Google Maps](https://maps.google.com).
2. Right-click on your house or target location.
3. Click on the latitude/longitude numbers at the top of the menu (e.g., `48.85831, 2.29442`) to copy them to your clipboard.

In the Tasmota Web UI, go to **Consoles -> Console** and enter the following commands, substituting your copied coordinates:

```console
Latitude 48.85831
Longitude 2.29442
Restart 1
```

### 5. Verify Operation
Once Tasmota restarts, check the **Console**. You should see the script activate and subscribe to your local region's geohash grids:

```text
Thunderstorm Monitor Started. Lat: 48.85831 Lon: 2.29442 Radius: 10.0 km
Subscribing to narrow regions: ['blitzortung/1.1/u/0/v/#', 'blitzortung/1.1/u/0/u/#']
```

## Advanced Configuration

You can easily tweak the script's behavior by editing the `CONFIGURATION PARAMETERS` section directly at the very top of `thunderstorm.be`:

```berry
var CONFIG_DANGER_RADIUS_KM = 10.0          # Distance in km to trigger a shutdown
var CONFIG_SAFE_POWER_THRESHOLD = 10.0      # Watts. Load below this is considered "idle"
var CONFIG_RECOVERY_TIMEOUT_MINUTES = 15    # Minutes of silence before re-arming
var CONFIG_IDLE_TIMEOUT_SECONDS = 60        # Seconds of continuous idle before shutting off
```

*(Note: To force the script to ignore appliances and shut down immediately on every strike, simply set `CONFIG_SAFE_POWER_THRESHOLD` to a massive number like `9999.0`)*

## Credits
https://github.com/mrk-its/homeassistant-blitzortung
