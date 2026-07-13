import json
import pathlib
import sys
import unittest
import urllib.error
from unittest import mock


sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import aicompanion_ai_proxy as proxy  # noqa: E402


class FakeResponse:
    status = 200
    headers = {"Content-Type": "application/json"}

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, traceback):
        return False

    def read(self):
        return b'{"choices":[{"message":{"content":"ok"}}]}'


class AiCompanionProxyTests(unittest.TestCase):
    def test_valid_chat_payload_requires_messages(self):
        payload = {"model": "M2-her", "messages": [{"role": "user", "content": "hi"}]}

        self.assertTrue(proxy.is_valid_chat_payload(json.dumps(payload).encode("utf-8")))
        self.assertFalse(proxy.is_valid_chat_payload(b'{"model":"M2-her"}'))
        self.assertFalse(proxy.is_valid_chat_payload(b"not json"))

    def test_normalize_minimax_payload_replaces_old_deepseek_fields(self):
        raw_body = json.dumps(
            {
                "model": "deepseek-v4-pro",
                "thinking": {"type": "disabled"},
                "messages": [{"role": "user", "content": "hi"}],
            }
        ).encode("utf-8")

        normalized = proxy.normalize_chat_payload_for_upstream(raw_body, proxy.DEFAULT_UPSTREAM)
        payload = json.loads(normalized.decode("utf-8"))

        self.assertEqual("M2-her", payload["model"])
        self.assertNotIn("thinking", payload)

    def test_forward_with_retries_recovers_from_transient_url_error(self):
        config = proxy.ProxyConfig("https://example.test/chat/completions", "MINIMAX_API_KEY", 1)
        calls = []

        def fake_urlopen(request, timeout):
            calls.append((request, timeout))
            if len(calls) == 1:
                raise urllib.error.URLError("temporary EOF")

            return FakeResponse()

        with mock.patch.object(proxy.urllib.request, "urlopen", side_effect=fake_urlopen):
            with mock.patch.object(proxy.time, "sleep") as sleep:
                status, headers, body, attempts, elapsed_ms = proxy.forward_with_retries(
                    b'{"messages":[{"role":"user","content":"hi"}]}',
                    "test-key",
                    config,
                )

        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Type"], "application/json")
        self.assertEqual(body, b'{"choices":[{"message":{"content":"ok"}}]}')
        self.assertEqual(attempts, 2)
        self.assertGreaterEqual(elapsed_ms, 0)
        self.assertEqual(len(calls), 2)
        sleep.assert_called_once()

    def test_normalize_mainland_phone_accepts_only_valid_china_mobile_numbers(self):
        self.assertEqual("13800138000", proxy.normalize_mainland_phone("13800138000"))
        self.assertEqual("13800138000", proxy.normalize_mainland_phone("+86 138 0013 8000"))
        self.assertEqual("", proxy.normalize_mainland_phone("12800138000"))
        self.assertEqual("", proxy.normalize_mainland_phone("1380013800"))
        self.assertEqual("", proxy.normalize_mainland_phone("not-phone"))

    def test_sms_store_rate_limits_and_verifies_code(self):
        store = proxy.SmsVerificationStore()
        phone_number = "13800138000"
        client_ip = "127.0.0.1"
        secret = "sms-secret"

        allowed, reason = store.check_send_allowed(phone_number, client_ip, now=1000)
        self.assertTrue(allowed)
        self.assertEqual("ok", reason)

        store.record_send(phone_number, client_ip, "123456", secret, now=1000)
        allowed, reason = store.check_send_allowed(phone_number, client_ip, now=1010)
        self.assertFalse(allowed)
        self.assertEqual("too_soon", reason)

        self.assertFalse(store.verify(phone_number, "111111", secret, now=1020))
        self.assertTrue(store.verify(phone_number, "123456", secret, now=1021))
        self.assertFalse(store.verify(phone_number, "123456", secret, now=1022))

    def test_aliyun_rpc_signature_is_stable_for_known_params(self):
        params = {
            "Action": "SendSms",
            "Version": "2017-05-25",
            "RegionId": "cn-hangzhou",
            "PhoneNumbers": "13800138000",
            "SignName": "知夏",
            "TemplateCode": "SMS_123456789",
            "TemplateParam": '{"code":"123456"}',
            "Format": "JSON",
            "SignatureMethod": "HMAC-SHA1",
            "SignatureNonce": "nonce",
            "SignatureVersion": "1.0",
            "AccessKeyId": "testid",
            "Timestamp": "2026-06-17T00:00:00Z",
        }

        signature = proxy.aliyun_rpc_signature("POST", params, "testsecret")

        self.assertEqual(signature, proxy.aliyun_rpc_signature("POST", dict(reversed(list(params.items()))), "testsecret"))
        self.assertNotEqual("", signature)

    def test_aliyun_sms_error_parses_provider_payload(self):
        error = proxy.aliyun_sms_error_from_response(
            b'{"Code":"isv.BUSINESS_LIMIT_CONTROL","Message":"limit","RequestId":"request-1"}',
            fallback_code="HTTP_400",
        )

        self.assertEqual("isv.BUSINESS_LIMIT_CONTROL", error.code)
        self.assertEqual("limit", error.message)
        self.assertEqual("request-1", error.request_id)


if __name__ == "__main__":
    unittest.main()
