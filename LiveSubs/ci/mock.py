"""Local stand-ins for the translation server and the broadcast extension, to run the whole app path on a simulator."""
import asyncio, base64, json, socket, sys, websockets
got = {"bytes": 0, "setups": [], "sessions": 0}
SAY = ["גם היום,", " בערך בשמונה", " וחצי,", " יבואו לאסוף אותי.", " הו,", " אבל יורד", " שלג,", " אז אולי", " שוב,", " כמו אתמול,", " זה יהפוך", " לתשע."]
async def serve(ws):
    got["sessions"] += 1
    s = json.loads(await ws.recv())["setup"]; got["setups"].append(s)
    if got["sessions"] == 1:            # first try: reject, to prove the fallback works
        return await ws.close(1007, "Unknown name systemInstruction")
    assert s["generationConfig"]["translationConfig"]["targetLanguageCode"] == "he"
    await ws.send(json.dumps({"setupComplete": {}}).encode())
    n = 0
    async for m in ws:
        a = json.loads(m)["realtimeInput"]["audio"]; assert a["mimeType"] == "audio/pcm;rate=16000"
        got["bytes"] += len(base64.b64decode(a["data"])); n += 1
        if n % 4 == 0 and n // 4 <= len(SAY):
            await ws.send(json.dumps({"serverContent": {"inputTranscription": {"text": "雪が"}, "outputTranscription": {"text": SAY[n//4-1], "languageCode": "he"}}}))
        if n == 30 and got["sessions"] == 2:
            await ws.send(json.dumps({"goAway": {"timeLeft": "50s"}}))
async def main():
    async with websockets.serve(serve, "127.0.0.1", 8765):
        sock = None
        for _ in range(60):
            try: sock = socket.create_connection(("127.0.0.1", 47813), 1); break
            except OSError: await asyncio.sleep(1)
        assert sock, "app never opened its port"
        sock.setblocking(False); loop = asyncio.get_running_loop()
        for i in range(140):
            await loop.sock_sendall(sock, bytes(3200)); await asyncio.sleep(0.1)
        print(json.dumps({"bytes": got["bytes"], "sessions": got["sessions"], "keys": [sorted(s) for s in got["setups"]]}))
        await asyncio.sleep(int(sys.argv[1]) if len(sys.argv) > 1 else 8)
        assert got["sessions"] >= 3 and got["bytes"] > 300000, got
asyncio.run(main())
