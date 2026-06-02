import math
import json
import string
import mqtt

# ==============================================================================
# CONFIGURATION PARAMETERS
# ==============================================================================
var CONFIG_DANGER_RADIUS_KM = 10.0          # Distance in km to trigger a shutdown
var CONFIG_SAFE_POWER_THRESHOLD = 10.0      # Watts. Load below this is considered "idle"
var CONFIG_RECOVERY_TIMEOUT_MINUTES = 15    # Minutes of silence before re-arming
var CONFIG_IDLE_TIMEOUT_SECONDS = 60        # Seconds of continuous idle before shutting off
# ==============================================================================

class ThunderstormMonitor
    var home_lat, home_lon
    var danger_radius_km
    var last_strike_time
    var auto_recover_pending
    var user_override_on
    var script_action
    
    var safe_power_threshold
    var waiting_for_idle
    var idle_since_time

    def init()
        self.danger_radius_km = CONFIG_DANGER_RADIUS_KM
        self.last_strike_time = 0
        self.auto_recover_pending = false
        self.user_override_on = false
        self.script_action = false
        
        self.safe_power_threshold = CONFIG_SAFE_POWER_THRESHOLD
        self.waiting_for_idle = false
        self.idle_since_time = 0
        
        # Get coordinates from Tasmota Config
        var lat_res = tasmota.cmd("Latitude")
        self.home_lat = lat_res.find("Latitude") ? lat_res["Latitude"] : 48.8584
        var lon_res = tasmota.cmd("Longitude")
        self.home_lon = lon_res.find("Longitude") ? lon_res["Longitude"] : 2.2945
        
        var topics = self.get_subscription_topics(self.home_lat, self.home_lon, self.danger_radius_km, 3)
        
        print(string.format("Thunderstorm Monitor Started. Lat: %.5f Lon: %.5f Radius: %.1f km", self.home_lat, self.home_lon, self.danger_radius_km))
        print("Subscribing to narrow regions:", topics)
        
        var sub_func = def () 
            for topic : topics
                mqtt.subscribe(topic, def (topic, idx, payload_str, payload_bytes)
                    self.on_strike(payload_str)
                    return true
                end)
            end
        end
        
        # Subscribe immediately if already connected
        sub_func()
        
        # Also subscribe on reconnects
        tasmota.add_rule("mqtt#connected", sub_func)
        
        # Hook into Power changes to detect manual override
        tasmota.add_rule("Power1#state", def (value) self.on_power_change(value) end)
        
        # Setup background ticker to check for recovery every 10 seconds
        tasmota.set_timer(10000, def () self.check_recovery() end)
    end

    def get_subscription_topics(lat, lon, radius_km, precision)
        var topics = []
        var lat_offset = radius_km / 111.0
        var lon_offset = radius_km / (111.0 * math.cos(lat * math.pi / 180.0))
        
        var points = [
            [lat, lon],
            [lat + lat_offset, lon + lon_offset],
            [lat + lat_offset, lon - lon_offset],
            [lat - lat_offset, lon + lon_offset],
            [lat - lat_offset, lon - lon_offset]
        ]
        
        for p : points
            var gh = self.get_geohash(p[0], p[1], precision)
            var topic = "blitzortung/1.1/"
            for i : 0 .. precision-1
                topic += gh[i] + "/"
            end
            topic += "#"
            
            var found = false
            for t : topics
                if t == topic
                    found = true
                    break
                end
            end
            if !found
                topics.push(topic)
            end
        end
        return topics
    end

    def get_geohash(lat, lon, precision)
        var b32 = ["0","1","2","3","4","5","6","7","8","9","b","c","d","e","f","g","h","j","k","m","n","p","q","r","s","t","u","v","w","x","y","z"]
        var is_even = true
        var lat_min = -90.0, lat_max = 90.0
        var lon_min = -180.0, lon_max = 180.0
        var bit = 0
        var ch = 0
        var hash = ""
        
        while size(hash) < precision
            if is_even
                var mid = (lon_min + lon_max) / 2.0
                if lon > mid
                    ch = ch | (1 << (4 - bit))
                    lon_min = mid
                else
                    lon_max = mid
                end
            else
                var mid = (lat_min + lat_max) / 2.0
                if lat > mid
                    ch = ch | (1 << (4 - bit))
                    lat_min = mid
                else
                    lat_max = mid
                end
            end
            
            is_even = !is_even
            
            if bit < 4
                bit += 1
            else
                hash += b32[ch]
                bit = 0
                ch = 0
            end
        end
        return hash
    end

    def on_strike(payload_str)
        try
            # Tasmota Berry json.load fails on the massive 64-bit nanosecond timestamp
            # We strip it out manually before parsing, robustly handling any position
            var time_idx = string.find(payload_str, '"time":')
            if time_idx != -1
                var start_idx = time_idx
                if start_idx > 0 && payload_str[start_idx - 1] == "," # ','
                    start_idx -= 1
                end
                
                var end_idx = time_idx
                while end_idx < size(payload_str) && payload_str[end_idx] != "," && payload_str[end_idx] != "}" # ',' or '}'
                    end_idx += 1
                end
                
                if start_idx == time_idx && end_idx < size(payload_str) && payload_str[end_idx] == ","
                    end_idx += 1
                end
                
                payload_str = payload_str[0 .. start_idx - 1] + payload_str[end_idx .. size(payload_str) - 1]
            end
            
            var data = json.load(payload_str)
            if !data || !data.contains("lat") || !data.contains("lon") 
                print("JSON parse failed or missing lat/lon. Type of data:", type(data))
                print("Payload:", payload_str)
                return 
            end
            
            var strike_lat = data["lat"]
            var strike_lon = data["lon"]
            
            # Equirectangular approximation for distance
            var dy = (strike_lat - self.home_lat) * math.pi / 180.0
            var dx = (strike_lon - self.home_lon) * math.pi / 180.0 * math.cos(self.home_lat * math.pi / 180.0)
            var distance = math.sqrt(dx * dx + dy * dy) * 6371.0
            
            print(string.format("Strike evaluated. Distance: %.2f km", distance))
            
            if distance <= self.danger_radius_km
                var now = tasmota.rtc()["local"]
                self.last_strike_time = now # reset the 15-minute timer
                
                var power_state = tasmota.get_power()[0]
                if power_state == true
                    if !self.user_override_on
                        import energy
                        var pwr = nil
                        # Safe retrieval in case energy module doesn't exist
                        try
                            pwr = energy.active_power
                        except .. as e, m
                        end
                        
                        if type(pwr) == 'real' && pwr > self.safe_power_threshold
                            print(string.format("DANGER: Lightning %.2f km away, but appliance is active (%.1f W). Delaying shutdown.", distance, pwr))
                            self.waiting_for_idle = true
                            self.idle_since_time = 0
                        else
                            print(string.format("DANGER: Lightning strike %.2f km away! Shutting off relay.", distance))
                            self.script_action = true
                            self.auto_recover_pending = true
                            self.waiting_for_idle = false
                            tasmota.set_power(0, false)
                        end
                    else
                        print(string.format("Lightning strike %.2f km away, but user override is active. Keeping relay ON.", distance))
                    end
                end
            end
        except .. as e, m
            print("Exception in on_strike:", e, m)
        end
    end
    
    def on_power_change(value)
        if self.script_action
            # This was triggered by the script itself, ignore and clear the flag
            self.script_action = false
            return
        end
        
        # Manual action by user
        var now = tasmota.rtc()["local"]
        var storm_active = (self.last_strike_time > 0) && ((now - self.last_strike_time) < (CONFIG_RECOVERY_TIMEOUT_MINUTES * 60))
        
        if value == true
            if storm_active
                print("Manual override: Plug turned ON during storm. It will stay ON until storm ends.")
                self.user_override_on = true
                self.waiting_for_idle = false
            end
            self.auto_recover_pending = false
        else
            if storm_active
                print("Manual override: Plug turned OFF during storm. Cancelling auto-recovery.")
            end
            self.auto_recover_pending = false
            self.waiting_for_idle = false
        end
    end
    
    def check_recovery()
        var now = tasmota.rtc()["local"]
        var storm_active = (self.last_strike_time > 0) && ((now - self.last_strike_time) < (CONFIG_RECOVERY_TIMEOUT_MINUTES * 60))
        
        # If storm passed but we were still waiting for idle, disarm protection
        if self.waiting_for_idle && !storm_active
            self.waiting_for_idle = false
            print("Storm passed while appliance was active. Protection disarmed.")
        end
        
        # Idle tracking during active storm
        if self.waiting_for_idle && storm_active
            import energy
            var pwr = nil
            try
                pwr = energy.active_power
            except .. as e, m
            end
            
            if type(pwr) == 'real'
                if pwr > self.safe_power_threshold
                    self.idle_since_time = 0
                else
                    if self.idle_since_time == 0
                        self.idle_since_time = now
                    elif (now - self.idle_since_time) >= CONFIG_IDLE_TIMEOUT_SECONDS
                        print(string.format("Appliance has been idle for 60s (Power: %.1f W). Executing delayed safety shutdown.", pwr))
                        self.waiting_for_idle = false
                        self.idle_since_time = 0
                        self.script_action = true
                        self.auto_recover_pending = true
                        tasmota.set_power(0, false)
                    end
                end
            end
        end
        
        # Check if 15 minutes of silence have passed
        if self.last_strike_time > 0 && !storm_active
            
            if self.auto_recover_pending
                var power_state = tasmota.get_power()[0]
                if power_state == false
                    print("Storm passed. Auto-recovering relay to ON.")
                    self.script_action = true
                    tasmota.set_power(0, true)
                end
                self.auto_recover_pending = false
            end
            
            if self.user_override_on
                print("Storm passed. Rearming lightning protection.")
                self.user_override_on = false
            end
            
            # Reset strike time so we don't repeatedly trigger recovery logic
            self.last_strike_time = 0
        end
        
        # re-schedule the timer
        tasmota.set_timer(10000, def () self.check_recovery() end)
    end
end

# Make it global so we can access it from the console if needed
global.thunderstorm = ThunderstormMonitor()
