import requests
import os

ip = '192.168.178.101'
filename = 'thunderstorm.be'
size = os.path.getsize(filename)
url = f'http://{ip}/ufsu?fsz={size}'

with open(filename, 'rb') as f:
    files = {'ufsu': (filename, f, 'application/octet-stream')}
    print(f"Uploading {filename} to {url}...")
    try:
        r = requests.post(url, files=files, timeout=10)
        print("Status code:", r.status_code)
    except Exception as e:
        print("Error uploading:", e)
