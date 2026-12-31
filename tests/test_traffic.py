import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'core'))
import traffic  # noqa: E402


class TestTrafficClassifier(unittest.TestCase):
    def test_chat_conversation_response(self):
        ev = traffic.classify_line(
            'relay',
            '19:24:12 POST /backend-api/conversation -> 200 [142ms]',
        )
        self.assertIsNotNone(ev)
        self.assertEqual(ev['category'], 'chat')
        self.assertIn('响应模型处理结果', ev['story'])
        self.assertEqual(ev['latency_ms'], 142)
        self.assertTrue(ev['ok'])

    def test_codex_code_response(self):
        ev = traffic.classify_line(
            'relay',
            '19:24:18 POST /backend-api/codex/responses -> 200 [210ms]',
        )
        self.assertIsNotNone(ev)
        self.assertEqual(ev['category'], 'codex')
        self.assertIn('Codex', ev['story'])
        self.assertEqual(ev['source_node'], 'codex')
        self.assertEqual(ev['mid_node'], 'relay')

    def test_image_generation_response(self):
        ev = traffic.classify_line(
            'relay',
            '19:25:01 GET /backend-api/estuary/content?id=file_img_123 -> 200 [320ms]',
        )
        self.assertIsNotNone(ev)
        self.assertEqual(ev['category'], 'image')
        self.assertIn('生图', ev['story'])

    def test_remote_control_ws_open(self):
        ev = traffic.classify_line(
            'relay',
            '19:23:44 WS /wham/remote/control/server -> HTTP/1.1 101 Switching Protocols',
        )
        self.assertIsNotNone(ev)
        self.assertEqual(ev['category'], 'remote')
        self.assertIn('远程控制', ev['story'])
        self.assertTrue(ev['remote_open'])

    def test_mitm_ws_open(self):
        ev = traffic.classify_line(
            'tlsproxy',
            '19:23:45 MITM WS /wham/remote/control/client -> HTTP/1.1 101 [88ms]',
        )
        self.assertIsNotNone(ev)
        self.assertEqual(ev['category'], 'remote')
        self.assertEqual(ev['mid_node'], 'mitm')
        self.assertEqual(ev['latency_ms'], 88)

    def test_retry_auto_heal(self):
        ev = traffic.classify_line(
            'relay',
            '19:24:28 POST /backend-api/codex/responses -> 上游首连失败, 重试成功',
        )
        self.assertIsNotNone(ev)
        self.assertEqual(ev['category'], 'retry')
        self.assertIn('自动重试', ev['story'])

    def test_tailer_handles_missing_and_truncated_logs(self):
        with tempfile.TemporaryDirectory() as tmp:
            tailer = traffic.TrafficTailer(tmp)
            snap0 = tailer.poll()
            self.assertEqual(snap0['events'], [])
            self.assertEqual(snap0['stats']['total'], 0)

            relay_log = os.path.join(tmp, 'relay-access.log')
            with open(relay_log, 'w', encoding='utf-8') as f:
                f.write('19:24:01 POST /backend-api/conversation -> 200 [120ms]\n')
                f.write('19:24:02 WS /wham/remote/control/server -> HTTP/1.1 101\n')

            snap1 = tailer.poll()
            self.assertEqual(len(snap1['events']), 2)
            self.assertEqual(snap1['stats']['total'], 2)
            self.assertTrue(snap1['stats']['remote_live'])

            # Simulate log rotation/truncation
            with open(relay_log, 'w', encoding='utf-8') as f:
                f.write('19:26:00 POST /backend-api/codex/responses -> 200\n')

            snap2 = tailer.poll()
            self.assertEqual(len(snap2['events']), 1)
            self.assertEqual(snap2['events'][0]['category'], 'codex')


if __name__ == '__main__':
    unittest.main()
