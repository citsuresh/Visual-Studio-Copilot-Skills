#!/usr/bin/env python
"""Live microphone transcription with the Nemotron worker of the VS Copilot Chat Voice extension.

Captures the default input device (or --device), streams 16 kHz mono 16-bit PCM to the existing worker
(`VsCopilotChatVoice.Nemotron.exe --stream <model folder>`) and writes the growing transcript to files that
another process (or a person) can watch. Nothing is recorded to disk and nothing leaves the machine.

Files written next to this script (or to --out):
  transcript.txt   full transcript so far, rewritten atomically on every update (watch this one)
  events.jsonl     one JSON line per finished chunk and per throttled live update
  status.json      state, pid, listened seconds, input level, update counter
Stop with Ctrl+C, a file named stop.flag in the output folder, --idle-timeout-seconds without recognized speech, or the optional --max-seconds duration cap.

The worker accepts at most 300 s of audio per session, so a session is closed and a new one started every
--session-seconds (audio captured while the next worker loads is queued, not lost).
"""
import argparse
import base64
import ctypes
import glob
import json
import os
import queue
import re
import subprocess
import sys
import threading
import time
import xml.etree.ElementTree as ET
from datetime import datetime, timezone

SAMPLE_RATE = 16000
BLOCK_FRAMES = 8960          # 560 ms, the chunk size the worker uses
BYTES_PER_SECOND = SAMPLE_RATE * 2


class SpeechIdleTimeout:
	def __init__(self, seconds, clock=time.monotonic):
		self.seconds = seconds
		self.clock = clock
		self.last_user_speech = None

	def start(self):
		if self.last_user_speech is None:
			self.last_user_speech = self.clock()

	def note_user_speech(self, text):
		if text and text.strip():
			self.start()
			self.last_user_speech = self.clock()
			return True
		return False

	def expired(self):
		return self.seconds > 0 and self.last_user_speech is not None and self.clock() - self.last_user_speech >= self.seconds


def is_recent_agent_echo(text, speaking, now=None):
	try:
		spoken_at = datetime.strptime(speaking.get("utc", ""), "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=timezone.utc)
	except (TypeError, ValueError):
		return False
	now = now or datetime.now(timezone.utc)
	if (now - spoken_at).total_seconds() > 10:
		return False
	heard = re.findall(r"[a-z0-9']+", text.lower())
	spoken = re.findall(r"[a-z0-9']+", str(speaking.get("text", "")).lower())
	if not heard or not spoken:
		return False
	if heard == spoken:
		return True
	return len(heard) >= 3 and any(spoken[index:index + len(heard)] == heard for index in range(len(spoken) - len(heard) + 1))


def utc_now():
	return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"


def atomic_write(path, text):
	"""Replace a file atomically; retry because a watcher (the pill) may hold it open for a moment on Windows."""
	tmp = path + ".tmp"
	with open(tmp, "w", encoding="utf-8", newline="\n") as handle:
		handle.write(text)
	for attempt in range(25):
		try:
			os.replace(tmp, path)
			return
		except PermissionError:
			time.sleep(0.02)
	with open(path, "w", encoding="utf-8", newline="\n") as handle:  # last resort: plain overwrite
		handle.write(text)


def write_problem(out, detail, check_only=False):
	"""The listener cannot work here: say why in status.json (the pill shows it, Start-LiveChat.ps1 prints it) and return the exit code."""
	if check_only:
		print(json.dumps({"state": "setup-problem", "detail": detail}))
		return 5
	try:
		os.makedirs(out, exist_ok=True)
		atomic_write(os.path.join(out, "status.json"), json.dumps({"state": "setup-problem", "detail": detail, "pid": os.getpid(), "updatedUtc": utc_now()}, indent=1))
	except OSError as error:
		print("Could not record listener setup status: " + str(error), file=sys.stderr)
	print(detail, file=sys.stderr)
	return 5


def default_model():
	settings = os.path.join(os.environ.get("LOCALAPPDATA", ""), "VsCopilotChatVoice", "Settings", "global.xml")
	try:
		configured = ET.parse(settings).getroot().attrib.get("nemotronModel") or ""
	except (OSError, ET.ParseError):
		configured = ""
	if configured and os.path.isdir(configured):
		return configured
	cache = os.path.join(os.environ.get("LOCALAPPDATA", ""), "Microsoft", "Copilot", "Models", "Microsoft")
	candidates = [path for path in glob.glob(os.path.join(cache, "nemotron-speech-streaming-en-*", "v*")) if os.path.isdir(path)]
	return max(candidates, key=os.path.getmtime) if candidates else ""


def default_worker():
	bin_root = os.path.join(os.path.expanduser("~"), ".copilot", "toolkits", "VsCopilotChatVoice", "bin")
	try:
		versions = sorted(os.listdir(bin_root), key=lambda v: [int(p) if p.isdigit() else 0 for p in v.split(".")], reverse=True)
	except OSError:
		versions = []
	for version in versions:
		candidate = os.path.join(bin_root, version, "Nemotron", "VsCopilotChatVoice.Nemotron.exe")
		if os.path.isfile(candidate):
			return candidate
	extensions = os.path.join(os.environ.get("LOCALAPPDATA", ""), "Microsoft", "VisualStudio")
	candidates = [path for path in glob.glob(os.path.join(extensions, "*", "Extensions", "*", "Controller", "Nemotron", "VsCopilotChatVoice.Nemotron.exe")) if os.path.isfile(path)]
	# Prefer a normal VS profile to an experimental profile, then the most recently installed worker.
	candidates.sort(key=lambda path: (os.path.relpath(path, extensions).split(os.sep)[0].endswith("Exp"), -os.path.getmtime(path)))
	return candidates[0] if candidates else ""


def decode(payload):
	return base64.b64decode(payload).decode("utf-8")


class Worker:
	"""One Nemotron worker process (one streaming session)."""

	def __init__(self, exe, model, on_text):
		flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
		self.proc = subprocess.Popen([exe, "--stream", model], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
									 stderr=subprocess.PIPE, creationflags=flags)
		self.ready = threading.Event()
		self.done = threading.Event()
		self.partial = ""
		self.final = None
		self.bytes_sent = 0
		self.errors = []
		self._on_text = on_text
		threading.Thread(target=self._read_stdout, daemon=True).start()
		threading.Thread(target=self._read_stderr, daemon=True).start()

	def _read_stdout(self):
		for raw in self.proc.stdout:
			line = raw.decode("utf-8", "replace").strip()
			if not line.startswith("VCV1 "):
				continue
			kind, _, payload = line[5:].partition(" ")
			if kind == "READY":
				self.ready.set()
			elif kind == "TEXT":
				self.partial = decode(payload)
				self._on_text(self.partial)
			elif kind == "FINAL":
				self.final = decode(payload)
		self.done.set()

	def _read_stderr(self):
		for raw in self.proc.stderr:
			self.errors.append(raw.decode("utf-8", "replace").strip())

	def alive(self):
		return self.proc.poll() is None

	def send(self, data):
		self.proc.stdin.write(data)
		self.proc.stdin.flush()
		self.bytes_sent += len(data)

	def finish(self, timeout=90, heartbeat=None):
		try:
			self.proc.stdin.close()
		except OSError:
			pass
		deadline = time.monotonic() + timeout
		while not self.done.is_set():
			remaining = deadline - time.monotonic()
			if remaining <= 0 or self.done.wait(min(1.0, remaining)):
				break
			if heartbeat:
				heartbeat()
		process_deadline = time.monotonic() + 10
		while self.proc.poll() is None:
			remaining = process_deadline - time.monotonic()
			if remaining <= 0:
				self.proc.kill()
				break
			if heartbeat:
				heartbeat()
			time.sleep(min(0.25, remaining))
		return self.final if self.final is not None else self.partial

	def kill(self):
		if self.alive():
			self.proc.kill()


def rms_level(chunk):
	"""Rough input level 0..1 and the peak (0..1) from 16-bit little-endian samples (no numpy needed)."""
	import array
	samples = array.array("h")
	samples.frombytes(chunk[: len(chunk) // 2 * 2])
	if not samples:
		return 0.0, 0.0
	step = max(1, len(samples) // 400)
	picked = samples[::step]
	level = min(1.0, (sum(s * s for s in picked) / len(picked)) ** 0.5 / 8000.0)
	peak = max(max(samples), -min(samples)) / 32768.0
	return level, peak


def pause_chunks_from_file(path, default_chunks):
	"""The end-of-sentence pause in chunks from the pill's settings file (seconds, 0.5 to 5); the default when the file is missing or invalid."""
	try:
		with open(path, "r", encoding="utf-8") as handle:
			seconds = float(handle.read().strip())
	except (OSError, ValueError):
		return default_chunks
	if not 0.5 <= seconds <= 5.0:
		return default_chunks
	return max(1, round(seconds * SAMPLE_RATE / BLOCK_FRAMES))


def peak_from_file(path, default_peak):
	"""The level that counts as speech from the pill's settings file (a fraction of full scale, 0.005 to 0.1); the default when the file is missing or invalid."""
	try:
		with open(path, "r", encoding="utf-8") as handle:
			peak = float(handle.read().strip())
	except (OSError, ValueError):
		return default_peak
	return peak if 0.005 <= peak <= 0.1 else default_peak


def device_name_from_file(path):
	"""The input device the person chose in the pill's settings (input-device.txt); None means the system default."""
	try:
		with open(path, "r", encoding="utf-8") as handle:
			name = handle.read().strip()
	except OSError:
		return None
	return name or None


def find_input_device(sd, name):
	"""The index of the first input device called name, or None (the system default) when there is no such device now."""
	if not name:
		return None
	try:
		for index, device in enumerate(sd.query_devices()):
			if device["max_input_channels"] > 0 and device["name"] == name:
				return index
	except Exception:
		pass
	return None


def main():
	parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
	parser.add_argument("--out", default=os.path.join(os.path.expanduser("~"), ".copilot", "live-chat"), help="output folder (default: %%USERPROFILE%%\\.copilot\\live-chat)")
	parser.add_argument("--model", default=default_model(), help="existing Nemotron model folder (default: the extension setting)")
	parser.add_argument("--worker", default=default_worker(), help="VsCopilotChatVoice.Nemotron.exe")
	parser.add_argument("--device", default=None, help="input device index or name (default: system default)")
	parser.add_argument("--list-devices", action="store_true", help="list input devices and exit")
	parser.add_argument("--session-seconds", type=int, default=240, help="restart the worker after this much audio (max 290)")
	parser.add_argument("--idle-timeout-seconds", type=int, default=3600, help="stop after this long without recognized user speech")
	parser.add_argument("--max-seconds", type=int, default=0, help="optional total runtime limit in seconds (0 = unlimited)")
	parser.add_argument("--pause-seconds", type=float, default=1.1, help="a pause this long after speech ends the sentence (flushes its last words, starts a new paragraph)")
	parser.add_argument("--voice-peak", type=float, default=0.02, help="input peak (0..1) that counts as speech")
	parser.add_argument("--keep", action="store_true", help="keep the existing conversation files instead of clearing them at start")
	parser.add_argument("--print", action="store_true", dest="echo", help="also print live text to the console")
	parser.add_argument("--check-only", action="store_true", help="check dependencies and resolve paths without starting, recording or writing files")
	args = parser.parse_args()
	global _active_output, _active_check_only
	_active_output = args.out
	_active_check_only = args.check_only
	if args.idle_timeout_seconds < 1 or args.max_seconds < 0:
		parser.error("--idle-timeout-seconds must be positive and --max-seconds cannot be negative")
	def problem(detail):
		return write_problem(args.out, detail, check_only=args.check_only)

	problems = []
	sd = None
	try:
		import sounddevice as sd
	except (ImportError, OSError) as error:
		problems.append("The Python package sounddevice is missing or cannot be loaded (python -m pip install sounddevice): " + str(error))
	if args.list_devices:
		if sd is None:
			return problem("\n".join(problems))
		for index, device in enumerate(sd.query_devices()):
			if device["max_input_channels"] > 0:
				print(index, device["name"], device["default_samplerate"])
		print("default input:", sd.default.device[0])
		return 0
	if not args.model or not os.path.isdir(args.model):
		problems.append("The Nemotron speech model folder was not found in the extension settings or Visual Studio Copilot model cache. It is provided by Visual Studio: update Visual Studio to the latest version, or pass --model.")
	if not args.worker or not os.path.isfile(args.worker):
		problems.append("The Nemotron speech worker was not found in the VsCopilotChatVoice toolkit or installed Visual Studio extensions. It is provided by Visual Studio: update Visual Studio to the latest version, or pass --worker.")
	device = args.device
	if device is not None and str(device).isdigit():
		device = int(device)
	input_file = os.path.join(args.out, "input-device.txt")  # written by the pill's settings; the chosen microphone, read again about once a second
	chosen_name = None
	if device is None and sd is not None:
		chosen_name = device_name_from_file(input_file)
		device = find_input_device(sd, chosen_name)
	device_holder = [device]
	if sd is not None:
		try:
			input_device = sd.query_devices(device if device is not None else sd.default.device[0])
			if input_device["max_input_channels"] < 1:
				raise RuntimeError("the default device has no input")
			sd.check_input_settings(device=device, channels=1, dtype="int16", samplerate=SAMPLE_RATE)
		except (sd.PortAudioError, ValueError, RuntimeError) as error:
			problems.append("No usable microphone (" + str(error) + "). Check the default recording device; in Remote Desktop, enable remote audio recording.")
	if args.check_only:
		try:
			import tkinter
		except ImportError as error:
			problems.append("Python tkinter is required for the conversation window: " + str(error))
	if problems:
		return problem("\n".join(problems))
	if args.check_only:
		print(json.dumps({"state": "ready", "model": args.model, "worker": args.worker, "device": str(input_device["name"])}))
		return 0
	# One listener per machine; preflight must not take its mutex or disturb an existing listener.
	mutex = ctypes.windll.kernel32.CreateMutexW(None, False, "Global\\LiveChatListener")
	if ctypes.windll.kernel32.GetLastError() == 183:  # ERROR_ALREADY_EXISTS
		print("Another live chat listener is already running; only one can be active.", file=sys.stderr)
		return 4
	session_limit = min(args.session_seconds, 290) * BYTES_PER_SECOND
	pause_chunks = default_pause_chunks = max(1, round(args.pause_seconds * SAMPLE_RATE / BLOCK_FRAMES))
	pause_file = os.path.join(args.out, "pause-seconds.txt")  # written by the pill's settings; read again about once a second
	pause_checked = [0.0]
	peak_file = os.path.join(args.out, "mic-threshold.txt")  # written by the pill's settings, read with the pause
	voice_peak = args.voice_peak

	os.makedirs(args.out, exist_ok=True)
	transcript_path = os.path.join(args.out, "transcript.txt")
	events_path = os.path.join(args.out, "events.jsonl")
	status_path = os.path.join(args.out, "status.json")
	stop_path = os.path.join(args.out, "stop.flag")
	mic_flag = os.path.join(args.out, "mic-muted.flag")
	live_path = os.path.join(args.out, "live.txt")
	user_turns_path = os.path.join(args.out, "user_turns.jsonl")
	if os.path.exists(stop_path):
		os.remove(stop_path)
	if not args.keep:  # a new run starts with an empty conversation
		atomic_write(transcript_path, "")
		atomic_write(live_path, "")
		atomic_write(user_turns_path, "")
		atomic_write(os.path.join(args.out, "assistant_turns.jsonl"), "")
		atomic_write(os.path.join(args.out, "picked-up.jsonl"), "")

	history = []
	state = {"state": "starting", "pid": os.getpid(), "startedUtc": utc_now(), "updatedUtc": utc_now(),
			 "sessions": 0, "secondsListened": 0.0, "level": 0.0, "peak": 0.0, "maxPeak": 0.0, "updates": 0, "lastEventUtc": None,
			 "lastUserSpeechUtc": None, "device": str(input_device["name"])}
	lock = threading.Lock()
	last_status_heartbeat = [time.monotonic()]
	last_event_write = [0.0]
	idle_timeout = SpeechIdleTimeout(args.idle_timeout_seconds)
	termination_state = None

	def write_status(new_state=None):
		with lock:
			if new_state:
				state["state"] = new_state
			state["updatedUtc"] = utc_now()
			last_status_heartbeat[0] = time.monotonic()
			atomic_write(status_path, json.dumps(state, indent=1))

	def event(kind, text):
		with open(events_path, "a", encoding="utf-8") as handle:
			handle.write(json.dumps({"utc": utc_now(), "kind": kind, "text": text}, ensure_ascii=False) + "\n")

	def on_text(partial):
		with lock:
			text = "\n\n".join(history + [partial]).strip()
			atomic_write(transcript_path, text + "\n")
			atomic_write(live_path, partial.strip())
			state["updates"] += 1
			state["lastEventUtc"] = utc_now()
		if args.echo:
			print("\r" + partial[-110:], end="", flush=True)
		now = time.time()
		if now - last_event_write[0] > 1.0:
			last_event_write[0] = now
			event("live", partial)

	audio = queue.Queue()
	stop = threading.Event()
	last_audio = [time.time()]

	def callback(indata, frames, time_info, status):
		audio.put(bytes(indata))

	started = time.monotonic()
	write_status("starting")
	print("Listening. Stop with Ctrl+C or by creating", stop_path, flush=True)
	try:
		def open_stream():
			opened = sd.RawInputStream(samplerate=SAMPLE_RATE, channels=1, dtype="int16", blocksize=BLOCK_FRAMES, device=device_holder[0], callback=callback)
			opened.start()
			return opened

		try:
			streams = [open_stream()]
		except Exception as error:
			return write_problem(args.out, "The microphone could not be opened: " + str(error))
		try:
			while not stop.is_set():
				if os.path.exists(os.path.join(args.out, "closed.flag")):
					stop.set()
					break
				worker = Worker(args.worker, args.model, on_text)
				created, exited, kernel, user = (ctypes.c_ulonglong() for _ in range(4))
				if not ctypes.windll.kernel32.GetProcessTimes(ctypes.c_void_p(int(worker.proc._handle)), ctypes.byref(created), ctypes.byref(exited), ctypes.byref(kernel), ctypes.byref(user)):
					worker.kill()
					return write_problem(args.out, "Cannot record speech-worker ownership; no unverified worker will be left running.")
				try:
					atomic_write(os.path.join(args.out, "worker-process.json"), json.dumps({"pid": worker.proc.pid, "createdFileTime": str(created.value), "folder": os.path.abspath(args.out), "role": "worker"}))
				except OSError as error:
					worker.kill()
					return write_problem(args.out, "Cannot save speech-worker ownership: " + str(error))
				state["sessions"] += 1
				write_status("loading-model")
				deadline = time.time() + 180
				while not worker.ready.is_set() and worker.alive() and time.time() < deadline:
					if os.path.exists(os.path.join(args.out, "closed.flag")):
						worker.kill()
						stop.set()
						break
					worker.ready.wait(0.5)
					if time.monotonic() - last_status_heartbeat[0] >= 1.0:
						write_status()
				if stop.is_set():
					break
				if not worker.ready.is_set():
					worker.kill()
					state["detail"] = "The speech model worker did not become ready: " + " | ".join(worker.errors[-3:])
					print(state["detail"], file=sys.stderr)
					write_status("worker-failed")
					return 3
				idle_timeout.start()
				write_status("listening")
				state["silentSeconds"] = 0.0
				voiced_seen = False
				silent_chunks = 0
				paused = False
				while not stop.is_set() and worker.bytes_sent < session_limit and worker.alive():
					if os.path.exists(stop_path) or os.path.exists(os.path.join(args.out, "closed.flag")):
						stop.set()
						break
					if args.max_seconds and time.monotonic() - started >= args.max_seconds:
						termination_state = "duration-limit"
						state["detail"] = "Stopped after the configured maximum runtime of %s seconds." % args.max_seconds
						stop.set()
						break
					if idle_timeout.expired() and not worker.partial.strip():
						termination_state = "idle-timeout"
						state["detail"] = "Stopped after %s seconds without recognized user speech." % args.idle_timeout_seconds
						stop.set()
						break
					try:
						chunk = audio.get(timeout=0.5)
					except queue.Empty:
						if time.time() - last_audio[0] > 3.0:  # the input device stopped delivering audio (seen with a redirected remote microphone): reopen it
							event("audio-stalled", "no audio for 3 s; reopening the input")
							try:
								streams[0].abort()
								streams[0].close()
							except Exception:
								pass
							try:
								streams[0] = open_stream()
							except Exception as error:
								event("audio-reopen-failed", str(error))
							last_audio[0] = time.time()
							write_status("no-audio")
						if time.monotonic() - last_status_heartbeat[0] >= 1.0:
							write_status()
						continue
					last_audio[0] = time.time()
					if time.monotonic() - pause_checked[0] >= 1.0:
						pause_checked[0] = time.monotonic()
						pause_chunks = pause_chunks_from_file(pause_file, default_pause_chunks)
						voice_peak = peak_from_file(peak_file, args.voice_peak)
						if args.device is None:
							wanted = device_name_from_file(input_file)
							if wanted != chosen_name:
								chosen_name = wanted
								device_holder[0] = find_input_device(sd, wanted)
								event("input-changed", wanted or "system default")
								try:
									streams[0].abort()
									streams[0].close()
								except Exception:
									pass
								try:
									streams[0] = open_stream()
									state["device"] = str(sd.query_devices(device_holder[0] if device_holder[0] is not None else sd.default.device[0])["name"])
								except Exception as error:
									event("audio-reopen-failed", str(error))
									device_holder[0] = None  # the chosen microphone cannot be opened: fall back to the system default
									try:
										streams[0] = open_stream()
									except Exception as fallback_error:
										event("audio-reopen-failed", str(fallback_error))
								last_audio[0] = time.time()
					if state.get("state") == "no-audio":
						write_status("listening")
					if os.path.exists(mic_flag):
						chunk = bytes(len(chunk))  # muted: send silence, so timing is kept and any pending words are flushed by the pause
						state["muted"] = True
					else:
						state["muted"] = False
					try:
						worker.send(chunk)
					except OSError:
						break
					state["secondsListened"] = round(state["secondsListened"] + len(chunk) / BYTES_PER_SECOND, 2)
					level, peak = rms_level(chunk)
					state["level"] = round(level, 3)
					state["peak"] = round(peak, 4)
					state["maxPeak"] = round(max(state["maxPeak"], peak), 4)
					if peak >= voice_peak:
						voiced_seen, silent_chunks = True, 0
					elif voiced_seen:
						silent_chunks += 1
						if silent_chunks >= pause_chunks:
							if not worker.partial.strip():  # a noise, or the agent's own voice: nothing was recognised, so keep this session (a restart would leave the listener deaf for about 2 s)
								voiced_seen, silent_chunks = False, 0
								continue
							paused = True
							break
					state["silentSeconds"] = round(silent_chunks * BLOCK_FRAMES / SAMPLE_RATE, 2) if voiced_seen else 0.0
					if time.monotonic() - last_status_heartbeat[0] >= 1.0:
						write_status()
				final = worker.finish(heartbeat=write_status)
				with lock:
					if final.strip():
						history.append(final.strip())
					atomic_write(transcript_path, "\n\n".join(history).strip() + "\n")
				event("final", final)
				if final.strip():
					try:
						with open(os.path.join(args.out, "speaking.json"), "r", encoding="utf-8") as handle:
							speaking = json.load(handle)
					except (OSError, ValueError):
						speaking = {}
					if not is_recent_agent_echo(final, speaking):
						idle_timeout.note_user_speech(final)
						state["lastUserSpeechUtc"] = utc_now()
					with open(user_turns_path, "a", encoding="utf-8") as turns:
						turns.write(json.dumps({"utc": utc_now(), "text": final.strip()}, ensure_ascii=False) + "\n")
				if termination_state == "idle-timeout" and final.strip() and not idle_timeout.expired():
					termination_state = None
					state.pop("detail", None)
					stop.clear()
					paused = True
				atomic_write(live_path, "")
				if not paused and not worker.alive() and not stop.is_set() and worker.bytes_sent < session_limit:
					state["detail"] = "The speech worker ended unexpectedly: " + " | ".join(worker.errors[-3:])
					print(state["detail"], file=sys.stderr)
					write_status("worker-failed")
					return 3
		finally:
			try:
				streams[0].close()
			except Exception:
				pass
	except KeyboardInterrupt:
		state["detail"] = "Stopped by Ctrl+C."
	if termination_state:
		write_status(termination_state)
	else:
		if not state.get("detail"):
			state["detail"] = "The conversation was closed." if os.path.exists(os.path.join(args.out, "closed.flag")) else "Stopped by the person."
		write_status("stopped")
	print("\nStopped. Transcript:", transcript_path)
	return 0


_active_output = None
_active_check_only = False


def report_listener_failure(out, detail):
	try:
		os.makedirs(out, exist_ok=True)
		atomic_write(os.path.join(out, "status.json"), json.dumps({"state": "listener-failed", "detail": detail, "pid": os.getpid(), "updatedUtc": utc_now()}, indent=1))
	except OSError as error:
		print("Could not record listener failure status: " + str(error), file=sys.stderr)


if __name__ == "__main__":
	try:
		sys.exit(main())
	except Exception as error:
		detail = "The listener failed unexpectedly: " + str(error)
		print(detail, file=sys.stderr)
		if _active_output and not _active_check_only:
			report_listener_failure(_active_output, detail)
		sys.exit(3)
