"""Offline tests for pickup ordering; no window or transcript files are changed."""
import importlib.util
import os
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import MagicMock, patch

sys.dont_write_bytecode = True
PILL = Path(__file__).resolve().parents[2] / "live-chat" / "scripts" / "live_chat_pill.py"
spec = importlib.util.spec_from_file_location("live_chat_pill_under_test", PILL)
pill = importlib.util.module_from_spec(spec)
sys.path.insert(0, str(PILL.parent))  # the pill imports its sibling modules
spec.loader.exec_module(pill)


class PickupOrderingTests(unittest.TestCase):
    def user(self, utc, text, turn_id, **flags):
        return {"role": "user", "utc": utc, "text": text, "turnId": turn_id, **flags}

    def test_picked_up_cards_follow_pickup_time_in_conversation_without_changing_timestamps(self):
        first = self.user("2026-01-01T00:00:01.000Z", "first", "2026-01-01T00:00:01.000Z#1")
        reply = {"role": "bot", "utc": "2026-01-01T00:00:02.000Z", "text": "reply"}
        cancelled = self.user("2026-01-01T00:00:03.000Z", "cancelled", "2026-01-01T00:00:03.000Z#1", cancelled=True)
        second = self.user("2026-01-01T00:00:04.000Z", "second", "2026-01-01T00:00:04.000Z#1")
        final_reply = {"role": "bot", "utc": "2026-01-01T00:00:05.000Z", "text": "final reply"}
        batch_second = self.user("2026-01-01T00:00:06.000Z", "batch second", "2026-01-01T00:00:06.000Z#1")
        batch_first = self.user("2026-01-01T00:00:07.000Z", "batch first", "2026-01-01T00:00:07.000Z#1")
        original = [first, reply, cancelled, second, final_reply, batch_second, batch_first]
        pickups = [
            {"turnId": batch_second["turnId"], "turnUtc": batch_second["utc"], "pickedUpUtc": "2026-01-01T00:00:08.000Z", "order": 4},
            {"turnId": second["turnId"], "turnUtc": second["utc"], "pickedUpUtc": "2026-01-01T00:00:04.500Z", "order": 2},
            {"turnId": batch_first["turnId"], "turnUtc": batch_first["utc"], "pickedUpUtc": "2026-01-01T00:00:08.000Z", "order": 3},
            {"turnId": first["turnId"], "turnUtc": first["utc"], "pickedUpUtc": "2026-01-01T00:00:01.500Z", "order": 1},
            {"turnId": cancelled["turnId"], "turnUtc": cancelled["utc"], "pickedUpUtc": "2026-01-01T00:00:00.500Z", "order": 5},
            {"turnId": "bad", "pickedUpUtc": "not-a-date", "order": 6},
        ]

        ordered = pill.order_items_for_display(original, pickups)

        self.assertEqual([turn["text"] for turn in ordered], [
            "first", "reply", "cancelled", "second", "final reply", "batch first", "batch second",
        ])
        self.assertTrue(ordered[2]["cancelled"])
        self.assertEqual([turn["utc"] for turn in original], [
            "2026-01-01T00:00:01.000Z", "2026-01-01T00:00:02.000Z", "2026-01-01T00:00:03.000Z",
            "2026-01-01T00:00:04.000Z", "2026-01-01T00:00:05.000Z", "2026-01-01T00:00:06.000Z",
            "2026-01-01T00:00:07.000Z",
        ])

    def test_older_page_keeps_its_order_when_new_pickup_records_arrive(self):
        first = self.user("2026-01-01T00:00:01.000Z", "first", "t1")
        reply = {"role": "bot", "utc": "2026-01-01T00:00:02.000Z", "text": "reply"}
        second = self.user("2026-01-01T00:00:03.000Z", "second", "t2")
        initial = [first, reply, second]
        frozen = [pill.item_order_key(turn) for turn in initial]
        arrivals = [
            {"turnId": "t1", "turnUtc": first["utc"], "pickedUpUtc": "2026-01-01T00:00:10.000Z", "order": 1},
            {"turnId": "t2", "turnUtc": second["utc"], "pickedUpUtc": "2026-01-01T00:00:11.000Z", "order": 2},
        ]
        newest = {"role": "bot", "utc": "2026-01-01T00:00:12.000Z", "text": "new reply"}

        ordered = pill.order_items_for_display(initial + [newest], arrivals, frozen)

        self.assertEqual([pill.item_order_key(turn) for turn in ordered[:len(initial)]], frozen)
        self.assertIs(ordered[-1], newest)

    def test_display_identity_signature_detects_reorder_of_identical_text(self):
        first = self.user("2026-01-01T00:00:01.000Z", "same text", "t1")
        second = self.user("2026-01-01T00:00:02.000Z", "same text", "t2")

        self.assertNotEqual(pill.item_order_signature([first, second]), pill.item_order_signature([second, first]))

    def test_problem_card_keeps_its_time_order_before_a_later_notice(self):
        notice = {"role": "bot", "utc": "2026-01-01T00:00:02.000Z", "text": "notice"}
        problem = {"role": "bot", "utc": "2026-01-01T00:00:01.000Z", "text": "Problem", "_status": True, "problem": True}

        ordered = pill.order_items_for_display([notice, problem], [])

        self.assertEqual([turn["text"] for turn in ordered], ["Problem", "notice"])

    def test_pickup_events_do_not_reorder_cancelled_cards(self):
        cancelled = self.user("2026-01-01T00:00:01.000Z", "cancelled", "t1", cancelled=True)
        ordinary = {"role": "bot", "utc": "2026-01-01T00:00:02.000Z", "text": "reply"}
        event = {"turnId": "t1", "turnUtc": cancelled["utc"], "pickedUpUtc": "2026-01-01T00:00:10.000Z", "order": 1}

        ordered = pill.order_items_for_display([cancelled, ordinary], [event])

        self.assertIs(ordered[0], cancelled)
        self.assertTrue(ordered[0]["cancelled"])


class WindowPlacementTests(unittest.TestCase):
    def fitted(self, keep_top, collapsed, top, height, needed):
        window = MagicMock(resizing=False, keep_top=keep_top, collapsed=collapsed, content_h=0, cards_max=100,
                           fixed_height=False, scrollbar_shown=False, width=400)
        window.canvas.cget.return_value = "0"
        window.root.winfo_x.return_value = 30
        window.root.winfo_y.return_value = top
        window.root.winfo_width.return_value = 400
        window.root.winfo_height.return_value = height
        window.root.winfo_reqheight.return_value = needed
        window.root.winfo_screenheight.return_value = 1000
        pill.Pill.fit(window)
        return window.root.geometry.call_args.args[0]

    def test_minimize_keeps_the_top_left_corner(self):
        self.assertEqual(self.fitted(True, True, 200, 500, 40), "400x40+30+200")

    def test_expanding_near_the_bottom_stays_on_screen(self):
        self.assertEqual(self.fitted(True, False, 900, 40, 500), "400x500+30+500")

    def test_ordinary_growth_keeps_the_bottom_edge(self):
        self.assertEqual(self.fitted(False, False, 600, 100, 300), "400x300+30+400")


class StartupTests(unittest.TestCase):
    def test_a_new_window_starts_refreshing(self):
        with tempfile.TemporaryDirectory() as folder:
            with patch.object(pill.Pill, "tick") as tick, patch.object(pill, "no_activate"):
                window = pill.Pill(folder, False)
            try:
                tick.assert_called_once_with()
            finally:
                window.root.destroy()


class ScrollPositionTests(unittest.TestCase):
    def scroll_moves(self, view):
        window = MagicMock(folder="unused-test-folder", hidden_before="", page_end=None, signature=None,
                           close_error="", collapsed=False, scroll_to=None, content_h=1000, stopped_since=None)
        window.session_markers.return_value = []
        window.canvas.yview.return_value = view
        window.canvas.cget.return_value = "100"
        window.flag_path.return_value = "unused-test-flag"
        with patch.object(pill, "read_json", return_value={"state": "listening"}), \
                patch.object(pill, "read_jsonl", return_value=[]), \
                patch.object(pill, "read_text", return_value=""):
            pill.Pill.tick_body(window)
        window.rebuild.assert_called_once()
        return [call.args[0] for call in window.canvas.yview_moveto.call_args_list]

    def test_rebuild_keeps_the_view_of_a_scrolled_up_reader(self):
        self.assertEqual(self.scroll_moves((0.1, 0.4)), [])

    def test_rebuild_follows_a_reader_at_the_bottom(self):
        self.assertEqual(self.scroll_moves((0.7, 1.0)), [1.0])


class CopyCardTests(unittest.TestCase):
    def test_icon_shows_on_the_hovered_card_and_copies_its_full_text(self):
        with tempfile.TemporaryDirectory() as folder:
            with patch.object(pill.Pill, "tick"), patch.object(pill, "no_activate"):
                window = pill.Pill(folder, False)
            try:
                text = "word " * 800
                window.rebuild([{"role": "user", "utc": "2026-01-01T00:00:00.000Z", "text": text}], "", False)
                canvas = window.canvas
                box = canvas.coords(window.copy_cards[0][0])
                with patch.object(canvas, "winfo_width", return_value=2000), patch.object(canvas, "winfo_height", return_value=20000):
                    window.hover_card(box[0] + 5, box[1] + 5)
                    self.assertTrue(canvas.find_withtag("copyicon"))
                    with patch.object(window.root, "clipboard_clear"), patch.object(window.root, "clipboard_append") as append:
                        window.copy_text(window.card_at(box[0] + 5, box[1] + 5)[1])
                    append.assert_called_once_with(text)
                    window.hover_card(-1, -1)
                    self.assertFalse(canvas.find_withtag("copyicon"))
            finally:
                window.root.destroy()


    def test_a_right_click_opens_the_menu_once(self):
        with tempfile.TemporaryDirectory() as folder:
            with patch.object(pill.Pill, "tick"), patch.object(pill, "no_activate"):
                window = pill.Pill(folder, False)
            try:
                window.root.update()
                with patch.object(window.menu, "tk_popup") as popup:
                    window.canvas.event_generate("<Button-3>", x=1, y=1)
                    window.root.update()
                self.assertEqual(popup.call_count, 1)
            finally:
                window.root.destroy()

    def test_the_menu_mutes_and_unmutes_with_matching_labels(self):
        with tempfile.TemporaryDirectory() as folder:
            with patch.object(pill.Pill, "tick"), patch.object(pill, "no_activate"):
                window = pill.Pill(folder, False)
            try:
                window.root.update()
                labels = lambda: [window.menu.entrycget(index, "label") for index in (1, 2)]
                with patch.object(window.menu, "tk_popup"):
                    event = MagicMock(widget=window.root, x_root=0, y_root=0)
                    window.show_menu(event)
                    self.assertEqual(labels(), ["Mute microphone", "Mute speaker"])
                    window.menu.invoke(1)
                    window.menu.invoke(2)
                    self.assertTrue((Path(folder) / "mic-muted.flag").exists())
                    self.assertTrue((Path(folder) / "voice-muted.flag").exists())
                    window.show_menu(event)
                    self.assertEqual(labels(), ["Unmute microphone", "Unmute speaker"])
                    window.menu.invoke(1)
                    self.assertFalse((Path(folder) / "mic-muted.flag").exists())
                self.assertNotIn("Stop listening", [window.menu.entrycget(index, "label") for index in range(window.menu.index("end") + 1) if window.menu.type(index) != "separator"])
            finally:
                window.root.destroy()


class AgentStateTests(unittest.TestCase):
    def away(self, started_ago, **file_ages):
        with tempfile.TemporaryDirectory() as folder:
            for name, age in file_ages.items():
                path = Path(folder) / name.replace("_", "-").replace("-txt", ".txt").replace("-flag", ".flag").replace("-pid", ".pid")
                path.write_text("x")
                stamp = time.time() - age
                os.utime(path, (stamp, stamp))
            started = datetime.now(timezone.utc) - timedelta(seconds=started_ago)
            return pill.agent_away_text(folder, {"startedUtc": started.strftime("%Y-%m-%dT%H:%M:%S.%fZ")})

    def test_waiting_speaking_or_recent_agent_is_not_reported(self):
        self.assertIsNone(self.away(600, listening_flag=1, agent_seen_txt=500))
        self.assertIsNone(self.away(600, speaker_pid=50, agent_seen_txt=500))
        self.assertIsNone(self.away(600, agent_seen_txt=10))
        self.assertIsNone(self.away(10))

    def test_an_absent_agent_is_reported_with_the_time(self):
        self.assertEqual(self.away(600, agent_seen_txt=150, listening_flag=150), "agent seen 2 min ago")
        self.assertEqual(self.away(600, agent_seen_txt=45), "agent seen 45 s ago")

    def test_activity_from_an_earlier_session_does_not_count(self):
        self.assertEqual(self.away(60, agent_seen_txt=900), "agent not seen yet")


    def test_an_unanswered_sentence_with_an_absent_agent_does_not_look_busy(self):
        with tempfile.TemporaryDirectory() as folder:
            def put(name, text):
                (Path(folder) / name).write_text(text, encoding="utf-8")
            stamp = lambda ago: (datetime.now(timezone.utc) - timedelta(seconds=ago)).strftime("%Y-%m-%dT%H:%M:%S.%fZ")
            put("status.json", '{"state": "listening", "startedUtc": "%s", "updatedUtc": "%s"}' % (stamp(600), stamp(0)))
            put("handled.txt", stamp(300))
            put("user_turns.jsonl", '{"utc": "%s", "text": "hello"}\n' % stamp(20))
            put("assistant_turns.jsonl", '{"utc": "%s", "text": "Saved.", "progress": true, "auto": true}\n' % stamp(10))
            put("speaker.pid", "1")
            put("agent-seen.txt", "x")
            os.utime(Path(folder) / "agent-seen.txt", (time.time() - 150,) * 2)
            with patch.object(pill.Pill, "tick"), patch.object(pill, "no_activate"):
                window = pill.Pill(folder, False)
            try:
                window.tick_body()
                self.assertEqual(window.state.cget("text"), "Not picked up \u00b7 agent seen 2 min ago")
                self.assertIsNone(window.think_item)
            finally:
                window.root.destroy()


class PinTests(unittest.TestCase):
    def test_the_pin_choice_is_applied_and_remembered(self):
        with tempfile.TemporaryDirectory() as folder:
            with patch.object(pill.Pill, "tick"), patch.object(pill, "no_activate"):
                window = pill.Pill(folder, False)
                try:
                    self.assertTrue(window.root.attributes("-topmost"))
                    window.pin_btn.invoke()
                    self.assertFalse(window.root.attributes("-topmost"))
                finally:
                    window.root.destroy()
                window = pill.Pill(folder, False)
                try:
                    self.assertFalse(window.root.attributes("-topmost"))
                finally:
                    window.root.destroy()

    def release(self, foreground, foreground_process=1, pinned=False):
        """The z-order calls made after the unpinned pill was raised over window 10."""
        bar = pill.live_chat_taskbar.TaskbarButton.__new__(pill.live_chat_taskbar.TaskbarButton)
        bar.user32, bar.is_pinned, bar.held_over = MagicMock(), lambda: pinned, 10
        bar.user32.GetForegroundWindow.return_value = foreground

        def process_of(handle, reference):
            reference._obj.value = foreground_process

        bar.user32.GetWindowThreadProcessId.side_effect = process_of
        bar.pill_handle = lambda: 5
        bar.release_pill()
        return [call.args[1] for call in bar.user32.SetWindowPos.call_args_list]

    def test_a_raised_pill_goes_behind_the_window_chosen_next(self):
        self.assertEqual(self.release(20), [pill.live_chat_taskbar.HWND_NOTOPMOST, 20])

    def test_a_raised_pill_stays_for_the_same_window_its_own_menu_or_when_pinned(self):
        self.assertEqual(self.release(10), [])
        self.assertEqual(self.release(20, foreground_process=os.getpid()), [])
        self.assertEqual(self.release(20, pinned=True), [])


class SettingsTests(unittest.TestCase):
    settings = pill.live_chat_settings

    def test_invalid_saved_values_fall_back_to_defaults_and_limits(self):
        clean = self.settings.clean_settings({"font_size": 99, "visible_cards": "x", "pause_seconds": 9,
                                              "colors": {"user_card": "red", "bot_card": "#ABCDEF"}})
        self.assertEqual((clean["font_size"], clean["visible_cards"], clean["pause_seconds"]), (20, 50, 5.0))
        self.assertNotIn("user_card", clean["colors"])  # invalid, and defaults are not stored
        self.assertEqual(clean["colors"]["bot_card"], "#abcdef")
        self.assertEqual(self.settings.clean_settings({"opacity": 5, "speech_rate": 99, "theme": "x", "card_padding": 1})["opacity"], 40)
        extremes = self.settings.clean_settings({"speech_rate": 99, "theme": "x", "card_padding": 1, "mic_threshold": 50, "positions": {"a": {"x": 1, "bottom": 2}, "b": 3}})
        self.assertEqual((extremes["speech_rate"], extremes["theme"], extremes["card_padding"], extremes["mic_threshold"]), (10, "dark", 4, 10.0))
        self.assertEqual(extremes["positions"], {"a": {"x": 1, "bottom": 2}})
        self.assertEqual(self.settings.clean_settings({})["font_size"], 12)
        self.assertIsNone(self.settings.clean_settings({})["pause_seconds"])

    def test_default_cards_keep_their_original_text_and_edge_and_custom_cards_stay_readable(self):
        self.assertEqual(self.settings.card_style("user_card", "#21402d"), ("#d9f7e1", "#2f6b47"))
        self.assertEqual(self.settings.card_style("bot_card", "#ffffff")[0], "#14181f")
        self.assertEqual(self.settings.card_style("bot_card", "#000000")[0], "#f2f4f8")

    def test_ctrl_wheel_changes_the_font_size_within_limits_and_it_is_remembered(self):
        with tempfile.TemporaryDirectory() as folder:
            with patch.object(pill.Pill, "tick"), patch.object(pill, "no_activate"):
                window = pill.Pill(folder, False)
                try:
                    window.root.update()
                    self.assertEqual(window.f_body.cget("size"), 12)
                    window.on_wheel(MagicMock(state=0x0004, delta=120))
                    self.assertEqual((window.font_size, window.f_body.cget("size")), (13, 13))
                    window.on_wheel(MagicMock(state=0x0004, delta=-120))
                    window.on_wheel(MagicMock(state=0x0004, delta=-120))
                    self.assertEqual(window.font_size, 11)
                    for _ in range(30):
                        window.on_wheel(MagicMock(state=0x0004, delta=-120))
                    self.assertEqual(window.font_size, 9)
                finally:
                    window.root.destroy()
                window = pill.Pill(folder, False)
                try:
                    self.assertEqual(window.font_size, 9)
                finally:
                    window.root.destroy()

    def test_the_dialog_follows_ctrl_wheel_and_changes_apply_at_once(self):
        with tempfile.TemporaryDirectory() as folder:
            with patch.object(pill.Pill, "tick"), patch.object(pill, "no_activate"):
                window = pill.Pill(folder, False)
                try:
                    window.root.update()
                    window.open_settings()
                    dialog = window.settings_dialog
                    window.root.update()
                    self.assertFalse((Path(folder) / "pause-seconds.txt").exists())  # opening the dialog changes nothing
                    window.on_wheel(MagicMock(state=0x0004, delta=120))
                    self.assertEqual(int(dialog.font.get()), 13)
                    dialog.font.set(16)
                    window.root.update()
                    self.assertEqual(window.font_size, 16)
                    window.set_pause_seconds(3.0)
                    self.assertEqual((Path(folder) / "pause-seconds.txt").read_text(), "3.0")
                    window.set_colour("mic_bar", "#112233")
                    self.assertEqual(window.mic_level.itemcget(window.mic_level.bar, "fill"), "#112233")
                    window.set_visible_cards(20)
                    self.assertEqual(window.visible_cards, 20)
                    dialog.reset()
                    window.root.update()
                    self.assertEqual((window.font_size, window.visible_cards, window.pause_seconds), (12, 50, None))
                    self.assertFalse((Path(folder) / "pause-seconds.txt").exists())
                    self.assertEqual(window.colors, self.settings.DEFAULT_COLORS)
                    dialog.close()
                    self.assertIsNone(window.settings_dialog)
                finally:
                    window.root.destroy()


class ExtraSettingsTests(unittest.TestCase):
    settings = pill.live_chat_settings

    def make(self, folder):
        return pill.Pill(folder, False)

    def test_handover_files_follow_the_settings_and_defaults_remove_them(self):
        with tempfile.TemporaryDirectory() as folder:
            with patch.object(pill.Pill, "tick"), patch.object(pill, "no_activate"):
                window = self.make(folder)
                try:
                    window.root.update()
                    window.set_speech_rate(4)
                    self.assertEqual((Path(folder) / "speech-rate.txt").read_text(), "4")
                    window.set_mic_threshold(5.0)
                    self.assertEqual((Path(folder) / "mic-threshold.txt").read_text(), "0.05")
                    window.set_acknowledge(False)
                    self.assertTrue((Path(folder) / "acknowledge-off.flag").exists())
                    window.set_input_device("USB Mic")
                    window.set_voice("Microsoft Zira Desktop")
                    self.assertEqual((Path(folder) / "input-device.txt").read_text(), "USB Mic")
                    self.assertEqual((Path(folder) / "voice-name.txt").read_text(), "Microsoft Zira Desktop")
                    window.reset_settings()
                    for name in ("speech-rate.txt", "mic-threshold.txt", "acknowledge-off.flag", "input-device.txt", "voice-name.txt"):
                        self.assertFalse((Path(folder) / name).exists())
                finally:
                    window.root.destroy()

    def test_theme_recolours_and_is_remembered_and_padding_applies(self):
        with tempfile.TemporaryDirectory() as folder:
            with patch.object(pill.Pill, "tick"), patch.object(pill, "no_activate"):
                window = self.make(folder)
                try:
                    window.root.update()
                    window.set_theme("light")
                    self.assertEqual(window.root.cget("bg"), "#f4f6fa")
                    self.assertEqual(window.top.cget("bg"), "#f4f6fa")
                    self.assertEqual(window.colors["user_card"], "#c9ecd5")
                    window.set_colour("user_card", "#123456")
                    window.set_card_padding(20)
                    window.set_opacity(70)
                    self.assertEqual(float(window.root.attributes("-alpha")), 0.7)
                finally:
                    window.root.destroy()
                window = self.make(folder)
                try:
                    self.assertEqual((window.theme, window.pad_x, window.opacity), ("light", 20, 70))
                    self.assertEqual(window.colors["user_card"], "#123456")
                    self.assertEqual(window.colors["bot_card"], "#cfe2fa")
                    window.reset_settings()
                    self.assertEqual((window.theme, window.pad_x, window.root.cget("bg")), ("dark", 10, "#1b1f2a"))
                finally:
                    window.root.destroy()

    def test_theme_switch_with_the_dialog_open_keeps_its_text_readable(self):
        with tempfile.TemporaryDirectory() as folder:
            with patch.object(pill.Pill, "tick"), patch.object(pill, "no_activate"):
                window = self.make(folder)
                try:
                    window.root.update()
                    window.open_settings()
                    for theme in ("light", "contrast", "dark"):
                        window.set_theme(theme)
                        ui = self.settings.THEMES[theme]["ui"]
                        label = window.settings_dialog.window.winfo_children()[0].winfo_children()[1]
                        self.assertEqual((label.cget("fg"), label.cget("bg")), (ui["fg"], ui["bg"]))
                finally:
                    window.root.destroy()

    def test_window_place_is_kept_per_monitor_layout(self):
        with tempfile.TemporaryDirectory() as folder:
            with patch.object(pill.Pill, "tick"), patch.object(pill, "no_activate"):
                with patch.object(self.settings, "screen_layout", return_value=("A", (0, 0, 1920, 1080))):
                    window = self.make(folder)
                    try:
                        window.root.geometry("+100+200")
                        window.root.update()
                        window.save_state()
                    finally:
                        window.root.destroy()
                    window = self.make(folder)
                    try:
                        window.root.update()
                        self.assertEqual(window.root.winfo_x(), 100)
                    finally:
                        window.root.destroy()
                with patch.object(self.settings, "screen_layout", return_value=("B", (0, 0, 1920, 1080))):
                    window = self.make(folder)
                    try:
                        window.root.update()
                        self.assertNotEqual(window.root.winfo_x(), 100)  # another arrangement: its own (default) place
                    finally:
                        window.root.destroy()


class ListenerPauseTests(unittest.TestCase):
    def test_the_listener_finds_the_chosen_microphone_by_name(self):
        spec = importlib.util.spec_from_file_location("live_transcribe_device", PILL.parent / "live_transcribe.py")
        listener = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(listener)

        class FakeSounddevice:
            @staticmethod
            def query_devices():
                return [{"name": "Speakers", "max_input_channels": 0}, {"name": "Mic A", "max_input_channels": 1}, {"name": "USB Mic", "max_input_channels": 2}]

        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "input-device.txt")
            self.assertIsNone(listener.device_name_from_file(path))
            Path(path).write_text("USB Mic")
            self.assertEqual(listener.device_name_from_file(path), "USB Mic")
        self.assertEqual(listener.find_input_device(FakeSounddevice, "USB Mic"), 2)
        self.assertIsNone(listener.find_input_device(FakeSounddevice, "Speakers"))
        self.assertIsNone(listener.find_input_device(FakeSounddevice, "Unplugged"))
        self.assertIsNone(listener.find_input_device(FakeSounddevice, None))

    def test_the_listener_reads_the_threshold_from_the_settings_file(self):
        spec = importlib.util.spec_from_file_location("live_transcribe_threshold", PILL.parent / "live_transcribe.py")
        listener = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(listener)
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "mic-threshold.txt")
            self.assertEqual(listener.peak_from_file(path, 0.02), 0.02)
            for text, expected in (("0.05", 0.05), ("0.5", 0.02), ("abc", 0.02)):
                Path(path).write_text(text)
                self.assertEqual(listener.peak_from_file(path, 0.02), expected)

    def test_the_listener_reads_the_pause_from_the_settings_file(self):
        spec = importlib.util.spec_from_file_location("live_transcribe_under_test", PILL.parent / "live_transcribe.py")
        listener = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(listener)
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "pause-seconds.txt")
            self.assertEqual(listener.pause_chunks_from_file(path, 7), 7)
            for text, expected in (("2.0", round(2.0 * listener.SAMPLE_RATE / listener.BLOCK_FRAMES)), ("0.1", 7), ("abc", 7)):
                Path(path).write_text(text)
                self.assertEqual(listener.pause_chunks_from_file(path, 7), expected)


if __name__ == "__main__":
    unittest.main()
