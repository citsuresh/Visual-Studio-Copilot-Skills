"""Settings of the live-chat pill: the values, their limits and the dialog that changes them.

The values are kept in pill-settings.json by the pill. The dialog applies every change at once (live preview).
Settings that other programs need are handed over as small files in the data folder: pause-seconds.txt and
mic-threshold.txt (read by live_transcribe.py), speech-rate.txt (read by Talk.cs) and acknowledge-off.flag
(checked by Watch-Acknowledge.ps1).
"""
import ctypes
import os
import re
import subprocess
import tkinter as tk
import tkinter.font as tkfont
from tkinter import colorchooser

FONT_RANGE = (9, 20)
CARDS_RANGE = (10, 200)
PAUSE_RANGE = (0.5, 5.0)
OPACITY_RANGE = (40, 100)
RATE_RANGE = (-10, 10)
THRESHOLD_RANGE = (0.5, 10.0)  # microphone level, in percent of full scale, that counts as speech
PADDING_RANGE = (4, 24)
SPACING_RANGE = (2, 20)
DEFAULT_FONT = 12
DEFAULT_VISIBLE_CARDS = 50
DEFAULT_OPACITY = 95
DEFAULT_RATE = 0
DEFAULT_THRESHOLD = 2.0
DEFAULT_PADDING = 10
DEFAULT_SPACING = 6
DEFAULT_FAMILY = "Segoe UI"
FONT_FAMILIES = ("Segoe UI", "Calibri", "Arial", "Verdana", "Tahoma", "Consolas", "Cascadia Mono")
PAUSE_FILE = "pause-seconds.txt"  # read by live_transcribe.py while it listens
THRESHOLD_FILE = "mic-threshold.txt"  # read by live_transcribe.py while it listens (a fraction, 0.005 to 0.1)
RATE_FILE = "speech-rate.txt"  # read by Talk.cs before each reply is spoken
ACK_OFF_FLAG = "acknowledge-off.flag"  # while it exists Watch-Acknowledge.ps1 stays quiet
INPUT_FILE = "input-device.txt"  # the chosen microphone's name, read by live_transcribe.py while it listens
VOICE_FILE = "voice-name.txt"  # the chosen voice's name, read by Talk.cs before each reply is spoken
SYSTEM_DEFAULT = "System default"  # the menu entry for no choice
HEX = re.compile(r"^#[0-9a-fA-F]{6}$")

THEMES = {
	"dark": {
		"label": "Dark",
		"ui": {"bg": "#1b1f2a", "fg": "#f2f4f8", "muted": "#8b93a7", "surface": "#2d3446", "edge": "#46506a", "button": "#2a3350", "live": "#1b2f24"},
		"colors": {"user_card": "#21402d", "bot_card": "#1f3856", "work_card": "#35265a", "mic_bar": "#3ddc84", "voice_bar": "#4da3ff"},
		"style": {"user_card": ("#d9f7e1", "#2f6b47"), "bot_card": ("#dcecff", "#2f5f93"), "work_card": ("#e6d9ff", "#6a4fb0")},
	},
	"light": {
		"label": "Light",
		"ui": {"bg": "#f4f6fa", "fg": "#1b1f2a", "muted": "#5b647a", "surface": "#dde2ee", "edge": "#b6bfd3", "button": "#cfd6e6", "live": "#e3f2e8"},
		"colors": {"user_card": "#c9ecd5", "bot_card": "#cfe2fa", "work_card": "#e1d6f7", "mic_bar": "#1aa35a", "voice_bar": "#1f78d1"},
		"style": {"user_card": ("#10301c", "#7fbf98"), "bot_card": ("#10253f", "#7aa6d9"), "work_card": ("#2a1850", "#a58bdc")},
	},
	"contrast": {
		"label": "High contrast",
		"ui": {"bg": "#000000", "fg": "#ffffff", "muted": "#d0d0d0", "surface": "#1a1a1a", "edge": "#c0c0c0", "button": "#262626", "live": "#002a14"},
		"colors": {"user_card": "#003d1a", "bot_card": "#00205a", "work_card": "#3a006b", "mic_bar": "#00ff66", "voice_bar": "#66b3ff"},
		"style": {"user_card": ("#ffffff", "#00ff66"), "bot_card": ("#ffffff", "#66b3ff"), "work_card": ("#ffffff", "#d6b3ff")},
	},
}
DEFAULT_THEME = "dark"
DEFAULT_COLORS = THEMES[DEFAULT_THEME]["colors"]
COLOR_LABELS = (
	("user_card", "Your cards"),
	("bot_card", "Copilot's cards"),
	("work_card", "Working card"),
	("mic_bar", "Microphone bar"),
	("voice_bar", "Speaker bar"),
)
PALETTE_KEYS = tuple(THEMES[DEFAULT_THEME]["ui"])


def clamp(value, low, high):
	return min(max(value, low), high)


def is_number(value):
	return isinstance(value, (int, float)) and not isinstance(value, bool)


def clean_positions(saved):
	"""The remembered window places, one per arrangement of the monitors: {layout key: {"x", "bottom"}}."""
	places = {}
	if isinstance(saved, dict):
		for key, place in saved.items():
			if isinstance(key, str) and isinstance(place, dict) and isinstance(place.get("x"), int) and isinstance(place.get("bottom"), int):
				places[key] = {"x": place["x"], "bottom": place["bottom"]}
	return places


def clean_settings(saved):
	"""The settings from pill-settings.json, with anything missing or invalid replaced by its default.
	pause_seconds and mic_threshold are None when the person never changed them (the listener then keeps its own default).
	colors holds only the colours the person chose; the others come from the theme."""
	if not isinstance(saved, dict):
		saved = {}
	font, cards = saved.get("font_size"), saved.get("visible_cards")
	pause, threshold = saved.get("pause_seconds"), saved.get("mic_threshold")
	opacity, rate = saved.get("opacity"), saved.get("speech_rate")
	padding, spacing = saved.get("card_padding"), saved.get("card_spacing")
	theme = saved.get("theme") if saved.get("theme") in THEMES else DEFAULT_THEME
	family = saved.get("font_family")
	chosen = {}
	stored = saved.get("colors")
	if isinstance(stored, dict):
		for key in DEFAULT_COLORS:
			if isinstance(stored.get(key), str) and HEX.match(stored[key]) and stored[key].lower() != DEFAULT_COLORS[key]:
				chosen[key] = stored[key].lower()

	def whole(value, bounds, default):
		return clamp(int(value), *bounds) if is_number(value) else default

	return {
		"font_size": whole(font, FONT_RANGE, DEFAULT_FONT),
		"visible_cards": whole(cards, CARDS_RANGE, DEFAULT_VISIBLE_CARDS),
		"pause_seconds": round(clamp(float(pause), *PAUSE_RANGE), 1) if is_number(pause) else None,
		"mic_threshold": round(clamp(float(threshold), *THRESHOLD_RANGE), 1) if is_number(threshold) else None,
		"opacity": whole(opacity, OPACITY_RANGE, DEFAULT_OPACITY),
		"speech_rate": whole(rate, RATE_RANGE, DEFAULT_RATE),
		"card_padding": whole(padding, PADDING_RANGE, DEFAULT_PADDING),
		"card_spacing": whole(spacing, SPACING_RANGE, DEFAULT_SPACING),
		"acknowledge": saved.get("acknowledge") is not False,
		"highlight_word": saved.get("highlight_word") is not False,
		"show_time": saved.get("show_time") is not False,
		"font_family": family if isinstance(family, str) and family else DEFAULT_FAMILY,
		"input_device": saved.get("input_device") if isinstance(saved.get("input_device"), str) and saved.get("input_device") else None,
		"voice": saved.get("voice") if isinstance(saved.get("voice"), str) and saved.get("voice") else None,
		"theme": theme,
		"colors": chosen,
		"positions": clean_positions(saved.get("positions")),
	}


def theme_colors(theme, chosen):
	"""The colours in use: the theme's own, with the ones the person chose on top."""
	colours = dict(THEMES[theme]["colors"])
	colours.update(chosen)
	return colours


def channels(colour):
	return int(colour[1:3], 16), int(colour[3:5], 16), int(colour[5:7], 16)


def mix(colour, other, amount):
	"""colour moved by amount (0 to 1) towards other."""
	return "#%02x%02x%02x" % tuple(round(a + (b - a) * amount) for a, b in zip(channels(colour), channels(other)))


def is_dark(colour):
	red, green, blue = channels(colour)
	return (0.299 * red + 0.587 * green + 0.114 * blue) < 140


def card_style(key, fill, theme=DEFAULT_THEME):
	"""(text colour, edge colour) for a card of this kind: the theme's own pair for its own fill, a readable computed pair otherwise."""
	if fill == THEMES[theme]["colors"][key]:
		return THEMES[theme]["style"][key]
	dark = is_dark(fill)
	return ("#f2f4f8" if dark else "#14181f"), mix(fill, "#ffffff" if dark else "#000000", 0.35)


def palette_map(old_theme, new_theme):
	"""{old colour: new colour} for recolouring the widgets of the window when the theme changes."""
	old, new = THEMES[old_theme]["ui"], THEMES[new_theme]["ui"]
	return {old[key].lower(): new[key] for key in PALETTE_KEYS}


def write_value_file(folder, name, value):
	"""Hand a value to another program as a one-line file (None removes the file, so that program keeps its own default)."""
	path = os.path.join(folder, name)
	try:
		if value is None:
			if os.path.exists(path):
				os.remove(path)
		else:
			with open(path, "w", encoding="utf-8") as handle:
				handle.write(str(value))
	except OSError:
		pass


def write_pause_file(folder, seconds):
	write_value_file(folder, PAUSE_FILE, seconds)


def write_threshold_file(folder, percent):
	write_value_file(folder, THRESHOLD_FILE, None if percent is None else round(percent / 100.0, 4))


def write_rate_file(folder, rate):
	write_value_file(folder, RATE_FILE, None if rate == DEFAULT_RATE else rate)


def write_input_file(folder, name):
	write_value_file(folder, INPUT_FILE, name)


def write_voice_file(folder, name):
	write_value_file(folder, VOICE_FILE, name)


def list_input_devices():
	"""The names of the microphones, each once, in the order the system lists them (empty when sounddevice is not available)."""
	try:
		import sounddevice as sd
		names = []
		for device in sd.query_devices():
			if device["max_input_channels"] > 0 and device["name"] not in names:
				names.append(device["name"])
		return names
	except Exception:
		return []


_voices = []


def list_voices():
	"""The names of the enabled Windows voices (asked once, through Windows PowerShell; empty when that fails)."""
	if not _voices:
		try:
			script = "Add-Type -AssemblyName System.Speech; $s = New-Object System.Speech.Synthesis.SpeechSynthesizer; $s.GetInstalledVoices() | Where-Object { $_.Enabled } | ForEach-Object { $_.VoiceInfo.Name }"
			done = subprocess.run(["powershell.exe", "-NoProfile", "-Command", script], capture_output=True, text=True, timeout=20,
				creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
			_voices.extend(line.strip() for line in done.stdout.splitlines() if line.strip())
		except (OSError, subprocess.SubprocessError):
			pass
	return list(_voices)


def open_speech_properties():
	"""Open the legacy Windows Speech properties (sapi.cpl): the text-to-speech voice and speed, and the recognition settings."""
	try:
		panel = os.path.join(os.environ.get("SystemRoot", r"C:\Windows"), "System32", "Speech", "SpeechUX", "sapi.cpl")  # control.exe finds it only by its full path
		subprocess.Popen(["control.exe", panel])
		return os.path.exists(panel)
	except OSError:
		return False


def open_narrator_settings():
	"""Open Settings > Accessibility > Narrator, where natural voices are added (Add natural voices)."""
	try:
		os.startfile("ms-settings:easeofaccess-narrator")
		return True
	except OSError:
		return False


def test_voice(folder, script):
	"""Speak a short sentence with the chosen voice and speed (Test-Voice.ps1 reads the same files as the pill's replies do)."""
	try:
		subprocess.Popen(["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script, "-Folder", folder],
			creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
		return True
	except OSError:
		return False


def write_acknowledge_flag(folder, on):
	path = os.path.join(folder, ACK_OFF_FLAG)
	try:
		if on:
			if os.path.exists(path):
				os.remove(path)
		else:
			open(path, "w").close()
	except OSError:
		pass


def screen_layout():
	"""A key for the arrangement of the monitors (size and origin of the virtual screen, and the monitor count), so each
	arrangement remembers its own window place. Also returns the virtual screen as (left, top, width, height), or None."""
	try:
		metrics = ctypes.windll.user32.GetSystemMetrics
		left, top, width, height, count = metrics(76), metrics(77), metrics(78), metrics(79), metrics(80)
		if width > 0 and height > 0:
			return "%dx%d@%d,%d/%d" % (width, height, left, top, count), (left, top, width, height)
	except (AttributeError, OSError):
		pass
	return "default", None


class SettingsDialog:
	"""A small window with a control per setting; each change is applied at once through the pill."""

	def __init__(self, pill):
		self.pill = pill
		ui = pill.ui
		self.window = tk.Toplevel(pill.root)
		window = self.window
		window.title("Live chat settings")
		window.configure(bg=ui["bg"], padx=16, pady=12)
		window.attributes("-topmost", True)
		window.resizable(False, False)
		window.protocol("WM_DELETE_WINDOW", self.close)
		self.swatches = {}
		left = tk.Frame(window, bg=ui["bg"])
		left.grid(row=0, column=0, sticky="n")
		right = tk.Frame(window, bg=ui["bg"])
		right.grid(row=0, column=1, sticky="n", padx=(28, 0))

		row = self.heading(left, 0, "Appearance")
		self.theme_var = tk.StringVar(master=window, value=THEMES[pill.theme]["label"])
		row = self.choice(left, row, "Theme", [theme["label"] for theme in THEMES.values()], self.theme_var, self.pick_theme)
		families = [name for name in FONT_FAMILIES if name in tkfont.families(pill.root)] or [DEFAULT_FAMILY]
		if pill.font_family not in families:
			families.append(pill.font_family)
		self.family_var = tk.StringVar(master=window, value=pill.font_family)
		row = self.choice(left, row, "Font", families, self.family_var, pill.set_font_family)
		self.font = self.slider(left, row, "Font size", FONT_RANGE, 1, pill.font_size, pill.set_font_size)
		row += 1
		self.padding = self.slider(left, row, "Card padding", PADDING_RANGE, 1, pill.pad_x, pill.set_card_padding)
		row += 1
		self.spacing = self.slider(left, row, "Space between cards", SPACING_RANGE, 1, pill.gap, pill.set_card_spacing)
		row += 1
		self.opacity = self.slider(left, row, "Opacity (%)", OPACITY_RANGE, 5, pill.opacity, pill.set_opacity)
		row += 1
		self.cards = self.slider(left, row, "Cards per page", CARDS_RANGE, 10, pill.visible_cards, pill.set_visible_cards)
		row += 1
		self.time_var = tk.BooleanVar(master=window, value=pill.show_time)
		row = self.check(left, row, "Show the time on cards", self.time_var, lambda: pill.set_show_time(self.time_var.get()))
		self.highlight_var = tk.BooleanVar(master=window, value=pill.highlight_word)
		row = self.check(left, row, "Highlight the word being spoken", self.highlight_var, lambda: pill.set_highlight_word(self.highlight_var.get()))
		self.auto_var = tk.BooleanVar(master=window, value=not pill.fixed_height)
		row = self.check(left, row, "Height follows the conversation", self.auto_var, lambda: pill.set_auto_height(self.auto_var.get()))

		row = self.heading(right, 0, "Speech and microphone")
		devices = [SYSTEM_DEFAULT] + list_input_devices()
		if pill.input_device and pill.input_device not in devices:
			devices.append(pill.input_device)
		self.input_var = tk.StringVar(master=window, value=pill.input_device or SYSTEM_DEFAULT)
		row = self.choice(right, row, "Microphone", devices, self.input_var, self.pick_input)
		voices = [SYSTEM_DEFAULT] + list_voices()
		if pill.voice and pill.voice not in voices:
			voices.append(pill.voice)
		self.voice_var = tk.StringVar(master=window, value=pill.voice or SYSTEM_DEFAULT)
		row = self.choice(right, row, "Voice", voices, self.voice_var, self.pick_voice)
		voice_buttons = tk.Frame(right, bg=ui["bg"])
		voice_buttons.grid(row=row, column=0, columnspan=2, sticky="e", pady=(0, 4))
		tk.Button(voice_buttons, text="Add natural voices", command=open_narrator_settings).pack(side="left", padx=(0, 8))
		tk.Button(voice_buttons, text="Windows speech settings", command=open_speech_properties).pack(side="left", padx=(0, 8))
		tk.Button(voice_buttons, text="Test voice", command=self.test_voice).pack(side="left")
		row += 1
		self.rate = self.slider(right, row, "Speaking speed (0 = normal)", RATE_RANGE, 1, pill.speech_rate, pill.set_speech_rate)
		row += 1
		pause = pill.pause_seconds if pill.pause_seconds is not None else pill.default_pause
		self.pause = self.slider(right, row, "Pause that ends a sentence (s)", PAUSE_RANGE, 0.1, pause, pill.set_pause_seconds)
		row += 1
		threshold = pill.mic_threshold if pill.mic_threshold is not None else DEFAULT_THRESHOLD
		self.threshold = self.slider(right, row, "Microphone threshold (%)", THRESHOLD_RANGE, 0.1, threshold, pill.set_mic_threshold)
		row += 1
		self.note(right, row, "Lower picks up quieter speech. Speed applies to the next reply, pause and threshold to the next sentence.")
		row += 1
		self.ack_var = tk.BooleanVar(master=window, value=pill.acknowledge)
		row = self.check(right, row, "Say \"noted\" while the agent is busy", self.ack_var, lambda: pill.set_acknowledge(self.ack_var.get()))
		row = self.heading(right, row, "Colours")
		for key, label in COLOR_LABELS:
			tk.Label(right, text=label, bg=ui["bg"], fg=ui["fg"], font=("Segoe UI", 10)).grid(row=row, column=0, sticky="w", pady=3)
			swatch = tk.Button(right, width=10, relief="flat", bd=1, command=lambda name=key: self.choose(name),
					bg=pill.colors[key], activebackground=pill.colors[key])
			swatch.grid(row=row, column=1, sticky="e", padx=(12, 0), pady=3)
			self.swatches[key] = swatch
			row += 1

		buttons = tk.Frame(window, bg=ui["bg"])
		buttons.grid(row=1, column=0, columnspan=2, sticky="e", pady=(12, 0))
		tk.Button(buttons, text="Reset to defaults", command=self.reset).pack(side="left", padx=(0, 8))
		tk.Button(buttons, text="Close", command=self.close).pack(side="left")
		window.update_idletasks()
		x = pill.root.winfo_x() + max(0, (pill.root.winfo_width() - window.winfo_reqwidth()) // 2)
		y = max(0, pill.root.winfo_y() - window.winfo_reqheight() - 8)
		window.geometry("+%d+%d" % (x, y))

	def heading(self, parent, row, text):
		ui = self.pill.ui
		tk.Label(parent, text=text, bg=ui["bg"], fg=ui["muted"], font=("Segoe UI Semibold", 10)).grid(
			row=row, column=0, columnspan=2, sticky="w", pady=(8 if row else 0, 2))
		return row + 1

	def note(self, parent, row, text):
		ui = self.pill.ui
		tk.Label(parent, text=text, bg=ui["bg"], fg=ui["muted"], font=("Segoe UI", 9), wraplength=300, justify="left").grid(
			row=row, column=0, columnspan=2, sticky="w", pady=(0, 6))

	def slider(self, parent, row, label, bounds, step, value, command):
		ui = self.pill.ui
		tk.Label(parent, text=label, bg=ui["bg"], fg=ui["fg"], font=("Segoe UI", 10)).grid(row=row, column=0, sticky="w", pady=3)
		scale = tk.Scale(parent, from_=bounds[0], to=bounds[1], resolution=step, orient="horizontal", length=170,
				bg=ui["bg"], fg=ui["fg"], troughcolor=ui["surface"], highlightthickness=0, command=lambda text: command(float(text)))
		scale.set(value)
		scale.grid(row=row, column=1, sticky="e", padx=(12, 0))
		return scale

	def check(self, parent, row, label, variable, command):
		ui = self.pill.ui
		tk.Checkbutton(parent, text=label, variable=variable, command=command, bg=ui["bg"], fg=ui["fg"], selectcolor=ui["surface"],
				activebackground=ui["bg"], activeforeground=ui["fg"], highlightthickness=0, font=("Segoe UI", 10), anchor="w").grid(
			row=row, column=0, columnspan=2, sticky="w", pady=2)
		return row + 1

	def choice(self, parent, row, label, options, variable, command):
		ui = self.pill.ui
		tk.Label(parent, text=label, bg=ui["bg"], fg=ui["fg"], font=("Segoe UI", 10)).grid(row=row, column=0, sticky="w", pady=3)
		menu = tk.OptionMenu(parent, variable, *options, command=command)
		menu.configure(bg=ui["surface"], fg=ui["fg"], activebackground=ui["surface"], activeforeground=ui["fg"], highlightthickness=0, width=14)
		menu["menu"].configure(bg=ui["surface"], fg=ui["fg"])
		menu.grid(row=row, column=1, sticky="e", padx=(12, 0), pady=2)
		return row + 1

	def pick_input(self, label):
		self.pill.set_input_device(None if label == SYSTEM_DEFAULT else label)

	def pick_voice(self, label):
		self.pill.set_voice(None if label == SYSTEM_DEFAULT else label)

	def test_voice(self):
		test_voice(self.pill.folder, os.path.join(os.path.dirname(os.path.abspath(__file__)), "Test-Voice.ps1"))

	def pick_theme(self, label):
		for key, theme in THEMES.items():
			if theme["label"] == label:
				self.pill.set_theme(key)

	def choose(self, key):
		picked = colorchooser.askcolor(color=self.pill.colors[key], parent=self.window, title="Choose a colour")[1]
		if picked and HEX.match(picked):
			self.pill.set_colour(key, picked.lower())
			self.show_swatches()

	def show_swatches(self):
		for key, swatch in self.swatches.items():
			swatch.configure(bg=self.pill.colors[key], activebackground=self.pill.colors[key])

	def sync(self):
		"""Show the pill's current values (after a reset or a change made outside the dialog)."""
		pill = self.pill
		self.theme_var.set(THEMES[pill.theme]["label"])
		self.family_var.set(pill.font_family)
		self.input_var.set(pill.input_device or SYSTEM_DEFAULT)
		self.voice_var.set(pill.voice or SYSTEM_DEFAULT)
		self.font.set(pill.font_size)
		self.padding.set(pill.pad_x)
		self.spacing.set(pill.gap)
		self.opacity.set(pill.opacity)
		self.cards.set(pill.visible_cards)
		self.rate.set(pill.speech_rate)
		self.pause.set(pill.pause_seconds if pill.pause_seconds is not None else pill.default_pause)
		self.threshold.set(pill.mic_threshold if pill.mic_threshold is not None else DEFAULT_THRESHOLD)
		self.time_var.set(pill.show_time)
		self.highlight_var.set(pill.highlight_word)
		self.auto_var.set(not pill.fixed_height)
		self.ack_var.set(pill.acknowledge)
		self.show_swatches()

	def reset(self):
		self.pill.reset_settings()
		self.sync()

	def close(self):
		self.pill.settings_dialog = None
		self.window.destroy()
