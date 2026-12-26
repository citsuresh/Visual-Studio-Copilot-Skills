"""Offline tests for pickup ordering; no window or transcript files are changed."""
import importlib.util
from pathlib import Path
import sys
import unittest

sys.dont_write_bytecode = True
PILL = Path(__file__).resolve().parents[2] / "live-chat" / "scripts" / "live_chat_pill.py"
spec = importlib.util.spec_from_file_location("live_chat_pill_under_test", PILL)
pill = importlib.util.module_from_spec(spec)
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

    def test_pickup_events_do_not_reorder_cancelled_cards(self):
        cancelled = self.user("2026-01-01T00:00:01.000Z", "cancelled", "t1", cancelled=True)
        ordinary = {"role": "bot", "utc": "2026-01-01T00:00:02.000Z", "text": "reply"}
        event = {"turnId": "t1", "turnUtc": cancelled["utc"], "pickedUpUtc": "2026-01-01T00:00:10.000Z", "order": 1}

        ordered = pill.order_items_for_display([cancelled, ordinary], [event])

        self.assertIs(ordered[0], cancelled)
        self.assertTrue(ordered[0]["cancelled"])


if __name__ == "__main__":
    unittest.main()
