"""Settings of the live-chat pill: the values, their limits and the dialog that changes them.

The values are kept in pill-settings.json by the pill. The dialog applies every change at once (live preview).
"""
import os
import re
import tkinter as tk
from tkinter import colorchooser

FONT_RANGE = (9, 20)
CARDS_RANGE = (10, 200)
PAUSE_RANGE = (0.5, 5.0)
DEFAULT_FONT = 12
DEFAULT_VISIBLE_CARDS = 50
PAUSE_FILE = "pause-seconds.txt"  # read by live_transcribe.py while it listens
HEX = re.compile(r"^#[0-9a-fA-F]{6}$")

DEFAULT_COLORS = {
	"user_card": "#21402d",
	"bot_card": "#1f3856",
	"work_card": "#35265a",
	"mic_bar": "#3ddc84",
	"voice_bar": "#4da3ff",
}
COLOR_LABELS = (
	("user_card", "Your cards"),
	("bot_card", "Copilot's cards"),
	("work_card", "Working card"),
	("mic_bar", "Microphone bar"),
	("voice_bar", "Speaker bar"),
)
# The text and edge colours that belong to the default card colours; other card colours get computed ones.
DEFAULT_CARD_STYLE = {
	"user_card": ("#d9f7e1", "#2f6b47"),
	"bot_card": ("#dcecff", "#2f5f93"),
	"work_card": ("#e6d9ff", "#6a4fb0"),
}


def clamp(value, low, high):
	return min(max(value, low), high)


def clean_settings(saved):
	"""The settings from pill-settings.json, with anything missing or invalid replaced by its default.
	pause_seconds is None when the person never changed it (the listener then keeps its own default)."""
	if not isinstance(saved, dict):
		saved = {}
	font = saved.get("font_size")
	cards = saved.get("visible_cards")
	pause = saved.get("pause_seconds")
	colors = dict(DEFAULT_COLORS)
	stored = saved.get("colors")
	if isinstance(stored, dict):
		for key in DEFAULT_COLORS:
			if isinstance(stored.get(key), str) and HEX.match(stored[key]):
				colors[key] = stored[key].lower()
	return {
		"font_size": clamp(font, *FONT_RANGE) if isinstance(font, int) and not isinstance(font, bool) else DEFAULT_FONT,
		"visible_cards": clamp(cards, *CARDS_RANGE) if isinstance(cards, int) and not isinstance(cards, bool) else DEFAULT_VISIBLE_CARDS,
		"pause_seconds": round(clamp(float(pause), *PAUSE_RANGE), 1) if isinstance(pause, (int, float)) and not isinstance(pause, bool) else None,
		"colors": colors,
	}


def channels(colour):
	return int(colour[1:3], 16), int(colour[3:5], 16), int(colour[5:7], 16)


def mix(colour, other, amount):
	"""colour moved by amount (0 to 1) towards other."""
	return "#%02x%02x%02x" % tuple(round(a + (b - a) * amount) for a, b in zip(channels(colour), channels(other)))


def is_dark(colour):
	red, green, blue = channels(colour)
	return (0.299 * red + 0.587 * green + 0.114 * blue) < 140


def card_style(key, fill):
	"""(text colour, edge colour) for a card of this kind: the original pair for the default fill, a readable computed pair otherwise."""
	if fill == DEFAULT_COLORS[key]:
		return DEFAULT_CARD_STYLE[key]
	dark = is_dark(fill)
	return ("#f2f4f8" if dark else "#14181f"), mix(fill, "#ffffff" if dark else "#000000", 0.35)


def write_pause_file(folder, seconds):
	"""Hand the pause to the listener (None removes the file, so the listener keeps its own default)."""
	path = os.path.join(folder, PAUSE_FILE)
	try:
		if seconds is None:
			if os.path.exists(path):
				os.remove(path)
		else:
			with open(path, "w", encoding="utf-8") as handle:
				handle.write(str(seconds))
	except OSError:
		pass


class SettingsDialog:
	"""A small window with a slider per number and a colour button per colour; each change is applied at once through the pill."""

	def __init__(self, pill):
		self.pill = pill
		self.window = tk.Toplevel(pill.root)
		window = self.window
		window.title("Live chat settings")
		window.configure(bg="#1b1f2a", padx=16, pady=12)
		window.attributes("-topmost", True)
		window.resizable(False, False)
		window.protocol("WM_DELETE_WINDOW", self.close)
		self.swatches = {}
		row = 0
		self.font = self.slider(row, "Font size", FONT_RANGE, 1, pill.font_size, pill.set_font_size)
		row += 1
		self.cards = self.slider(row, "Cards per page", CARDS_RANGE, 10, pill.visible_cards, pill.set_visible_cards)
		row += 1
		pause = pill.pause_seconds if pill.pause_seconds is not None else pill.default_pause
		self.pause = self.slider(row, "Pause that ends a sentence (s)", PAUSE_RANGE, 0.1, pause, pill.set_pause_seconds)
		row += 1
		tk.Label(window, text="The pause applies from the next sentence.", bg="#1b1f2a", fg="#8b93a7",
				font=("Segoe UI", 9)).grid(row=row, column=0, columnspan=2, sticky="w", pady=(0, 8))
		row += 1
		for key, label in COLOR_LABELS:
			tk.Label(window, text=label, bg="#1b1f2a", fg="#f2f4f8", font=("Segoe UI", 10)).grid(row=row, column=0, sticky="w", pady=3)
			swatch = tk.Button(window, width=10, relief="flat", bd=1, command=lambda name=key: self.choose(name),
					bg=pill.colors[key], activebackground=pill.colors[key])
			swatch.grid(row=row, column=1, sticky="e", padx=(12, 0), pady=3)
			self.swatches[key] = swatch
			row += 1
		buttons = tk.Frame(window, bg="#1b1f2a")
		buttons.grid(row=row, column=0, columnspan=2, sticky="e", pady=(12, 0))
		tk.Button(buttons, text="Reset to defaults", command=self.reset).pack(side="left", padx=(0, 8))
		tk.Button(buttons, text="Close", command=self.close).pack(side="left")
		window.update_idletasks()
		x = pill.root.winfo_x() + max(0, (pill.root.winfo_width() - window.winfo_reqwidth()) // 2)
		y = max(0, pill.root.winfo_y() - window.winfo_reqheight() - 8)
		window.geometry("+%d+%d" % (x, y))

	def slider(self, row, label, bounds, step, value, command):
		tk.Label(self.window, text=label, bg="#1b1f2a", fg="#f2f4f8", font=("Segoe UI", 10)).grid(row=row, column=0, sticky="w", pady=3)
		scale = tk.Scale(self.window, from_=bounds[0], to=bounds[1], resolution=step, orient="horizontal", length=170,
				bg="#1b1f2a", fg="#f2f4f8", troughcolor="#2d3446", highlightthickness=0, command=lambda text: command(float(text)))
		scale.set(value)
		scale.grid(row=row, column=1, sticky="e", padx=(12, 0))
		return scale

	def choose(self, key):
		picked = colorchooser.askcolor(color=self.pill.colors[key], parent=self.window, title="Choose a colour")[1]
		if picked and HEX.match(picked):
			self.pill.set_colour(key, picked.lower())
			self.show_swatches()

	def show_swatches(self):
		for key, swatch in self.swatches.items():
			swatch.configure(bg=self.pill.colors[key], activebackground=self.pill.colors[key])

	def reset(self):
		self.pill.reset_settings()
		self.font.set(self.pill.font_size)
		self.cards.set(self.pill.visible_cards)
		self.pause.set(self.pill.default_pause)
		self.show_swatches()

	def close(self):
		self.pill.settings_dialog = None
		self.window.destroy()
