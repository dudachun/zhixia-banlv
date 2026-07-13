#!/usr/bin/env python3
"""Local development proxy for AI Companion MiniMax chat requests.

The iPhone app cannot read API keys from the Mac environment. During local
device testing, point the app at this proxy instead of the provider directly.
The app sends chat-completion JSON here, and this proxy adds the real provider
API key from the Mac environment before forwarding the request.

Provider region is decided by the API key and product audience, not by the
current VPN/Wi-Fi exit IP. This project defaults to mainland MiniMax routing
because the active keys and users are China mainland based.
"""

import argparse
import base64
import datetime as dt
import hashlib
import html
import hmac
import http.client
import json
import os
import random
import re
import secrets
import socket
import sqlite3
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer
from socketserver import ThreadingMixIn
from typing import Dict, List, Optional, Tuple


DEFAULT_UPSTREAM = "https://api.minimaxi.com/v1/text/chatcompletion_v2"
DEFAULT_API_KEY_ENV = "MINIMAX_API_KEY"
DEFAULT_MINIMAX_MODEL = "M2-her"
DEFAULT_REGION_POLICY = "cn-mainland-api-keys"
MAX_REQUEST_BYTES = 512 * 1024
MAX_AUTH_REQUEST_BYTES = 8 * 1024
MAX_APP_EVENT_REQUEST_BYTES = 64 * 1024
ADMIN_SESSION_COOKIE_NAME = "zhixia_admin_session"
ADMIN_SESSION_TTL_SECONDS = 8 * 60 * 60
TRANSIENT_UPSTREAM_ATTEMPTS = 3
SMS_CODE_TTL_SECONDS = 5 * 60
SMS_RESEND_COOLDOWN_SECONDS = 60
SMS_PHONE_WINDOW_SECONDS = 10 * 60
SMS_PHONE_WINDOW_LIMIT = 3
SMS_IP_WINDOW_SECONDS = 60 * 60
SMS_IP_WINDOW_LIMIT = 30
SMS_VERIFY_ATTEMPT_LIMIT = 5
MAINLAND_PHONE_PATTERN = re.compile(r"^1[3-9]\d{9}$")
LOCAL_USER_ID_PATTERN = re.compile(r"^[A-Za-z0-9._:-]{6,128}$")
ADMIN_PASSWORD_HASH_PATTERN = re.compile(r"^pbkdf2_sha256\$(\d+)\$([A-Za-z0-9_\-]{16,})\$([A-Za-z0-9_\-]{32,})$")


class ThreadingHTTPServer(ThreadingMixIn, HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class ProxyConfig:
    def __init__(
        self,
        upstream: str,
        api_key_env: str,
        timeout_seconds: int,
        sms_config: Optional["AliyunSmsConfig"] = None,
    ) -> None:
        self.upstream = upstream
        self.api_key_env = api_key_env
        self.timeout_seconds = timeout_seconds
        self.sms_config = sms_config or AliyunSmsConfig.from_environment(timeout_seconds)
        self.admin_database_path = os.environ.get(
            "ZHIXIA_ADMIN_DB_PATH",
            "/var/lib/zhixia-companion/admin.sqlite3",
        ).strip() or "/var/lib/zhixia-companion/admin.sqlite3"
        self.admin_db = AdminDatabase(self.admin_database_path)
        self.admin_username = os.environ.get("ZHIXIA_ADMIN_USERNAME", "admin").strip() or "admin"
        self.admin_password_hash = os.environ.get("ZHIXIA_ADMIN_PASSWORD_HASH", "").strip()
        self.admin_password_env = "ZHIXIA_ADMIN_PASSWORD"
        self.admin_session_secret = (
            resolve_secret("ZHIXIA_ADMIN_SESSION_SECRET")
            or self.admin_password_hash
            or resolve_secret(self.admin_password_env)
            or resolve_secret(api_key_env)
            or secrets.token_urlsafe(32)
        )


class AliyunSmsConfig:
    def __init__(
        self,
        access_key_id_env: str,
        access_key_secret_env: str,
        sign_name_env: str,
        template_code_env: str,
        region_id: str,
        endpoint: str,
        timeout_seconds: int,
    ) -> None:
        self.access_key_id_env = access_key_id_env
        self.access_key_secret_env = access_key_secret_env
        self.sign_name_env = sign_name_env
        self.template_code_env = template_code_env
        self.region_id = region_id
        self.endpoint = endpoint
        self.timeout_seconds = timeout_seconds

    @classmethod
    def from_environment(cls, timeout_seconds: int) -> "AliyunSmsConfig":
        return cls(
            access_key_id_env=os.environ.get("ALIYUN_ACCESS_KEY_ID_ENV", "ALIBABA_CLOUD_ACCESS_KEY_ID"),
            access_key_secret_env=os.environ.get("ALIYUN_ACCESS_KEY_SECRET_ENV", "ALIBABA_CLOUD_ACCESS_KEY_SECRET"),
            sign_name_env=os.environ.get("ALIYUN_SMS_SIGN_NAME_ENV", "ALIYUN_SMS_SIGN_NAME"),
            template_code_env=os.environ.get("ALIYUN_SMS_TEMPLATE_CODE_ENV", "ALIYUN_SMS_TEMPLATE_CODE"),
            region_id=os.environ.get("ALIYUN_SMS_REGION_ID", "cn-hangzhou").strip() or "cn-hangzhou",
            endpoint=os.environ.get("ALIYUN_SMS_ENDPOINT", "https://dysmsapi.aliyuncs.com/").strip()
            or "https://dysmsapi.aliyuncs.com/",
            timeout_seconds=int(os.environ.get("ALIYUN_SMS_TIMEOUT", str(min(timeout_seconds, 20)))),
        )

    @property
    def access_key_id(self) -> str:
        return resolve_secret(self.access_key_id_env)

    @property
    def access_key_secret(self) -> str:
        return resolve_secret(self.access_key_secret_env)

    @property
    def sign_name(self) -> str:
        return os.environ.get(self.sign_name_env, "").strip()

    @property
    def template_code(self) -> str:
        return os.environ.get(self.template_code_env, "").strip()

    @property
    def is_configured(self) -> bool:
        return bool(self.access_key_id and self.access_key_secret and self.sign_name and self.template_code)


class SmsVerificationRecord:
    def __init__(self, phone_number: str, code_hash: str, expires_at: float) -> None:
        self.phone_number = phone_number
        self.code_hash = code_hash
        self.expires_at = expires_at
        self.attempts = 0
        self.consumed = False


class SmsVerificationStore:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._records: Dict[str, SmsVerificationRecord] = {}
        self._phone_send_times: Dict[str, List[float]] = {}
        self._ip_send_times: Dict[str, List[float]] = {}

    def check_send_allowed(self, phone_number: str, client_ip: str, now: Optional[float] = None) -> Tuple[bool, str]:
        current = now or time.time()
        with self._lock:
            self._prune_locked(current)
            phone_times = self._phone_send_times.setdefault(phone_number, [])
            ip_times = self._ip_send_times.setdefault(client_ip, [])

            if phone_times and current - phone_times[-1] < SMS_RESEND_COOLDOWN_SECONDS:
                return False, "too_soon"
            if len(phone_times) >= SMS_PHONE_WINDOW_LIMIT:
                return False, "phone_limited"
            if len(ip_times) >= SMS_IP_WINDOW_LIMIT:
                return False, "ip_limited"

            return True, "ok"

    def record_send(self, phone_number: str, client_ip: str, code: str, hash_secret: str, now: Optional[float] = None) -> None:
        current = now or time.time()
        code_hash = hash_sms_code(phone_number, code, hash_secret)
        with self._lock:
            self._prune_locked(current)
            self._records[phone_number] = SmsVerificationRecord(
                phone_number=phone_number,
                code_hash=code_hash,
                expires_at=current + SMS_CODE_TTL_SECONDS,
            )
            self._phone_send_times.setdefault(phone_number, []).append(current)
            self._ip_send_times.setdefault(client_ip, []).append(current)

    def verify(self, phone_number: str, code: str, hash_secret: str, now: Optional[float] = None) -> bool:
        current = now or time.time()
        with self._lock:
            self._prune_locked(current)
            record = self._records.get(phone_number)
            if record is None or record.consumed or current > record.expires_at:
                return False
            if record.attempts >= SMS_VERIFY_ATTEMPT_LIMIT:
                return False

            record.attempts += 1
            expected_hash = hash_sms_code(phone_number, code, hash_secret)
            if not hmac.compare_digest(record.code_hash, expected_hash):
                return False

            record.consumed = True
            return True

    def _prune_locked(self, current: float) -> None:
        expired_records = [
            phone_number
            for phone_number, record in self._records.items()
            if record.consumed or current > record.expires_at
        ]
        for phone_number in expired_records:
            self._records.pop(phone_number, None)

        for phone_number, send_times in list(self._phone_send_times.items()):
            kept = [value for value in send_times if current - value < SMS_PHONE_WINDOW_SECONDS]
            if kept:
                self._phone_send_times[phone_number] = kept
            else:
                self._phone_send_times.pop(phone_number, None)

        for client_ip, send_times in list(self._ip_send_times.items()):
            kept = [value for value in send_times if current - value < SMS_IP_WINDOW_SECONDS]
            if kept:
                self._ip_send_times[client_ip] = kept
            else:
                self._ip_send_times.pop(client_ip, None)


SMS_VERIFICATION_STORE = SmsVerificationStore()
SMS_CODE_RANDOM = random.SystemRandom()


class AdminDatabase:
    def __init__(self, path: str) -> None:
        self.path = path
        self._lock = threading.Lock()
        directory = os.path.dirname(path)
        if directory:
            os.makedirs(directory, exist_ok=True)
        self._initialize()

    def _connect(self) -> sqlite3.Connection:
        connection = sqlite3.connect(self.path, timeout=15)
        connection.row_factory = sqlite3.Row
        connection.execute("PRAGMA journal_mode=WAL")
        connection.execute("PRAGMA foreign_keys=ON")
        return connection

    def _initialize(self) -> None:
        with self._lock, self._connect() as connection:
            connection.executescript(
                """
                CREATE TABLE IF NOT EXISTS app_users (
                    local_user_id TEXT PRIMARY KEY,
                    phone_number TEXT,
                    phone_masked TEXT,
                    nickname TEXT,
                    persona_id TEXT,
                    profile_configured INTEGER NOT NULL DEFAULT 0,
                    relationship_stage TEXT,
                    membership_product_id TEXT,
                    membership_label TEXT,
                    membership_status TEXT NOT NULL DEFAULT 'free',
                    membership_expires_at TEXT,
                    lifetime_cny REAL NOT NULL DEFAULT 0,
                    text_message_count INTEGER NOT NULL DEFAULT 0,
                    companion_reply_count INTEGER NOT NULL DEFAULT 0,
                    voice_call_count INTEGER NOT NULL DEFAULT 0,
                    video_call_count INTEGER NOT NULL DEFAULT 0,
                    voice_call_seconds INTEGER NOT NULL DEFAULT 0,
                    video_call_seconds INTEGER NOT NULL DEFAULT 0,
                    first_seen_at TEXT NOT NULL,
                    last_seen_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS usage_events (
                    id TEXT PRIMARY KEY,
                    local_user_id TEXT NOT NULL,
                    event_type TEXT NOT NULL,
                    amount INTEGER NOT NULL DEFAULT 1,
                    duration_seconds INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL,
                    FOREIGN KEY(local_user_id) REFERENCES app_users(local_user_id)
                );

                CREATE TABLE IF NOT EXISTS payments (
                    id TEXT PRIMARY KEY,
                    local_user_id TEXT NOT NULL,
                    transaction_id TEXT UNIQUE,
                    original_transaction_id TEXT,
                    product_id TEXT NOT NULL,
                    display_price TEXT,
                    amount_cny REAL NOT NULL DEFAULT 0,
                    purchased_at TEXT,
                    expires_at TEXT,
                    created_at TEXT NOT NULL,
                    FOREIGN KEY(local_user_id) REFERENCES app_users(local_user_id)
                );

                CREATE TABLE IF NOT EXISTS sms_logs (
                    id TEXT PRIMARY KEY,
                    phone_number TEXT NOT NULL,
                    phone_masked TEXT NOT NULL,
                    status TEXT NOT NULL,
                    provider_code TEXT,
                    message TEXT,
                    created_at TEXT NOT NULL
                );

                CREATE INDEX IF NOT EXISTS idx_app_users_phone ON app_users(phone_number);
                CREATE INDEX IF NOT EXISTS idx_app_users_last_seen ON app_users(last_seen_at DESC);
                CREATE INDEX IF NOT EXISTS idx_usage_events_user_created ON usage_events(local_user_id, created_at DESC);
                CREATE INDEX IF NOT EXISTS idx_payments_user_created ON payments(local_user_id, created_at DESC);
                CREATE INDEX IF NOT EXISTS idx_sms_logs_created ON sms_logs(created_at DESC);
                """
            )

    def upsert_user(self, payload: dict) -> dict:
        now = utc_now_iso()
        local_user_id = normalize_local_user_id(payload.get("localUserID"))
        if not local_user_id:
            raise ValueError("invalid_local_user_id")

        phone_number = normalize_mainland_phone(payload.get("phoneNumber"))
        nickname = normalize_text(payload.get("nickname"), 64)
        persona_id = normalize_text(payload.get("personaID"), 32)
        relationship_stage = normalize_text(payload.get("relationshipStage"), 64)
        product_id = normalize_text(payload.get("membershipProductID"), 96)
        membership_label = normalize_text(payload.get("membershipLabel"), 64)
        membership_status = "active" if product_id else "free"
        expires_at = normalize_text(payload.get("membershipExpiresAt"), 64)
        text_count = clamp_nonnegative_int(payload.get("textMessageCount"))
        reply_count = clamp_nonnegative_int(payload.get("companionReplyCount"))
        voice_count = clamp_nonnegative_int(payload.get("voiceCallCount"))
        video_count = clamp_nonnegative_int(payload.get("videoCallCount"))
        profile_configured = 1 if bool(payload.get("profileConfigured")) else 0

        with self._lock, self._connect() as connection:
            connection.execute(
                """
                INSERT INTO app_users (
                    local_user_id, phone_number, phone_masked, nickname, persona_id,
                    profile_configured, relationship_stage, membership_product_id,
                    membership_label, membership_status, membership_expires_at,
                    text_message_count, companion_reply_count, voice_call_count,
                    video_call_count, first_seen_at, last_seen_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(local_user_id) DO UPDATE SET
                    phone_number = COALESCE(excluded.phone_number, app_users.phone_number),
                    phone_masked = COALESCE(excluded.phone_masked, app_users.phone_masked),
                    nickname = COALESCE(NULLIF(excluded.nickname, ''), app_users.nickname),
                    persona_id = COALESCE(NULLIF(excluded.persona_id, ''), app_users.persona_id),
                    profile_configured = MAX(app_users.profile_configured, excluded.profile_configured),
                    relationship_stage = COALESCE(NULLIF(excluded.relationship_stage, ''), app_users.relationship_stage),
                    membership_product_id = excluded.membership_product_id,
                    membership_label = excluded.membership_label,
                    membership_status = excluded.membership_status,
                    membership_expires_at = excluded.membership_expires_at,
                    text_message_count = MAX(app_users.text_message_count, excluded.text_message_count),
                    companion_reply_count = MAX(app_users.companion_reply_count, excluded.companion_reply_count),
                    voice_call_count = MAX(app_users.voice_call_count, excluded.voice_call_count),
                    video_call_count = MAX(app_users.video_call_count, excluded.video_call_count),
                    last_seen_at = excluded.last_seen_at
                """,
                (
                    local_user_id,
                    phone_number or None,
                    masked_phone_number(phone_number) if phone_number else None,
                    nickname,
                    persona_id,
                    profile_configured,
                    relationship_stage,
                    product_id,
                    membership_label,
                    membership_status,
                    expires_at,
                    text_count,
                    reply_count,
                    voice_count,
                    video_count,
                    now,
                    now,
                ),
            )
            row = connection.execute(
                "SELECT * FROM app_users WHERE local_user_id = ?",
                (local_user_id,),
            ).fetchone()
            return row_to_user_summary(row)

    def record_usage(self, payload: dict) -> dict:
        local_user_id = normalize_local_user_id(payload.get("localUserID"))
        event_type = normalize_text(payload.get("eventType"), 64)
        if not local_user_id or event_type not in {
            "text_message",
            "companion_reply",
            "voice_call",
            "video_call",
            "app_open",
        }:
            raise ValueError("invalid_usage_event")

        amount = max(1, clamp_nonnegative_int(payload.get("amount"), default=1))
        duration_seconds = clamp_nonnegative_int(payload.get("durationSeconds"))
        now = utc_now_iso()

        with self._lock, self._connect() as connection:
            self._ensure_user_locked(connection, local_user_id, payload)
            connection.execute(
                """
                INSERT INTO usage_events (id, local_user_id, event_type, amount, duration_seconds, created_at)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                (secrets.token_urlsafe(18), local_user_id, event_type, amount, duration_seconds, now),
            )

            count_column = {
                "text_message": "text_message_count",
                "companion_reply": "companion_reply_count",
                "voice_call": "voice_call_count",
                "video_call": "video_call_count",
            }.get(event_type)
            if count_column:
                connection.execute(
                    f"UPDATE app_users SET {count_column} = {count_column} + ?, last_seen_at = ? WHERE local_user_id = ?",
                    (amount, now, local_user_id),
                )
            if event_type == "voice_call":
                connection.execute(
                    "UPDATE app_users SET voice_call_seconds = voice_call_seconds + ?, last_seen_at = ? WHERE local_user_id = ?",
                    (duration_seconds, now, local_user_id),
                )
            elif event_type == "video_call":
                connection.execute(
                    "UPDATE app_users SET video_call_seconds = video_call_seconds + ?, last_seen_at = ? WHERE local_user_id = ?",
                    (duration_seconds, now, local_user_id),
                )
            elif event_type == "app_open":
                connection.execute(
                    "UPDATE app_users SET last_seen_at = ? WHERE local_user_id = ?",
                    (now, local_user_id),
                )

            row = connection.execute(
                "SELECT * FROM app_users WHERE local_user_id = ?",
                (local_user_id,),
            ).fetchone()
            return row_to_user_summary(row)

    def record_purchase(self, payload: dict) -> dict:
        local_user_id = normalize_local_user_id(payload.get("localUserID"))
        product_id = normalize_text(payload.get("productID"), 96)
        if not local_user_id or product_id not in {"zhixia.vip.monthly", "zhixia.vip.yearly"}:
            raise ValueError("invalid_purchase_event")

        transaction_id = normalize_text(payload.get("transactionID"), 128)
        original_transaction_id = normalize_text(payload.get("originalTransactionID"), 128)
        display_price = normalize_text(payload.get("displayPrice"), 64)
        purchased_at = normalize_text(payload.get("purchasedAt"), 64) or utc_now_iso()
        expires_at = normalize_text(payload.get("expiresAt"), 64)
        amount_cny = product_amount_cny(product_id)
        now = utc_now_iso()

        with self._lock, self._connect() as connection:
            self._ensure_user_locked(connection, local_user_id, payload)
            inserted = connection.execute(
                """
                INSERT OR IGNORE INTO payments (
                    id, local_user_id, transaction_id, original_transaction_id, product_id,
                    display_price, amount_cny, purchased_at, expires_at, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    secrets.token_urlsafe(18),
                    local_user_id,
                    transaction_id or None,
                    original_transaction_id or None,
                    product_id,
                    display_price,
                    amount_cny,
                    purchased_at,
                    expires_at,
                    now,
                ),
            ).rowcount
            if inserted:
                connection.execute(
                    """
                    UPDATE app_users
                    SET lifetime_cny = lifetime_cny + ?,
                        membership_product_id = ?,
                        membership_label = ?,
                        membership_status = 'active',
                        membership_expires_at = ?,
                        last_seen_at = ?
                    WHERE local_user_id = ?
                    """,
                    (
                        amount_cny,
                        product_id,
                        membership_label_for_product(product_id),
                        expires_at,
                        now,
                        local_user_id,
                    ),
                )
            row = connection.execute(
                "SELECT * FROM app_users WHERE local_user_id = ?",
                (local_user_id,),
            ).fetchone()
            return row_to_user_summary(row)

    def record_sms_log(self, phone_number: str, status: str, provider_code: str = "", message: str = "") -> None:
        normalized_phone = normalize_mainland_phone(phone_number) or str(phone_number)
        with self._lock, self._connect() as connection:
            connection.execute(
                """
                INSERT INTO sms_logs (id, phone_number, phone_masked, status, provider_code, message, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    secrets.token_urlsafe(18),
                    normalized_phone,
                    masked_phone_number(normalized_phone),
                    normalize_text(status, 32),
                    normalize_text(provider_code, 64),
                    normalize_text(message, 240),
                    utc_now_iso(),
                ),
            )

    def summary(self) -> dict:
        with self._lock, self._connect() as connection:
            sms_cutoff = (
                dt.datetime.now(dt.timezone.utc) - dt.timedelta(hours=24)
            ).isoformat(timespec="seconds").replace("+00:00", "Z")
            totals = connection.execute(
                """
                SELECT
                    COUNT(*) AS total_users,
                    SUM(CASE WHEN membership_status = 'active' THEN 1 ELSE 0 END) AS premium_users,
                    COALESCE(SUM(lifetime_cny), 0) AS lifetime_cny,
                    COALESCE(SUM(text_message_count), 0) AS text_messages,
                    COALESCE(SUM(companion_reply_count), 0) AS companion_replies,
                    COALESCE(SUM(voice_call_count), 0) AS voice_calls,
                    COALESCE(SUM(video_call_count), 0) AS video_calls
                FROM app_users
                """
            ).fetchone()
            recent_sms_failures = connection.execute(
                """
                SELECT COUNT(*) AS count
                FROM sms_logs
                WHERE status != 'sent'
                  AND created_at >= ?
                """,
                (sms_cutoff,),
            ).fetchone()
            return {
                "totalUsers": int(totals["total_users"] or 0),
                "premiumUsers": int(totals["premium_users"] or 0),
                "lifetimeCny": float(totals["lifetime_cny"] or 0),
                "textMessages": int(totals["text_messages"] or 0),
                "companionReplies": int(totals["companion_replies"] or 0),
                "voiceCalls": int(totals["voice_calls"] or 0),
                "videoCalls": int(totals["video_calls"] or 0),
                "smsFailures24h": int(recent_sms_failures["count"] or 0),
            }

    def users(self, query: str = "", limit: int = 100, offset: int = 0) -> dict:
        limit = max(1, min(limit, 200))
        offset = max(0, offset)
        filters: List[str] = []
        params: List[object] = []
        if query:
            filters.append("(phone_number LIKE ? OR nickname LIKE ? OR local_user_id LIKE ?)")
            value = f"%{query}%"
            params.extend([value, value, value])
        where_clause = f"WHERE {' AND '.join(filters)}" if filters else ""
        with self._lock, self._connect() as connection:
            total = connection.execute(
                f"SELECT COUNT(*) AS count FROM app_users {where_clause}",
                params,
            ).fetchone()["count"]
            rows = connection.execute(
                f"""
                SELECT * FROM app_users
                {where_clause}
                ORDER BY datetime(last_seen_at) DESC
                LIMIT ? OFFSET ?
                """,
                params + [limit, offset],
            ).fetchall()
            return {
                "data": [row_to_user_summary(row) for row in rows],
                "meta": {"total": int(total), "limit": limit, "offset": offset},
            }

    def user_detail(self, local_user_id: str) -> Optional[dict]:
        with self._lock, self._connect() as connection:
            user = connection.execute(
                "SELECT * FROM app_users WHERE local_user_id = ?",
                (local_user_id,),
            ).fetchone()
            if user is None:
                return None
            payments = connection.execute(
                """
                SELECT product_id, display_price, amount_cny, purchased_at, expires_at, created_at
                FROM payments
                WHERE local_user_id = ?
                ORDER BY datetime(created_at) DESC
                LIMIT 20
                """,
                (local_user_id,),
            ).fetchall()
            events = connection.execute(
                """
                SELECT event_type, amount, duration_seconds, created_at
                FROM usage_events
                WHERE local_user_id = ?
                ORDER BY datetime(created_at) DESC
                LIMIT 50
                """,
                (local_user_id,),
            ).fetchall()
            detail = row_to_user_summary(user)
            detail["payments"] = [dict(row) for row in payments]
            detail["events"] = [dict(row) for row in events]
            return detail

    def delete_user_data(self, payload: dict) -> dict:
        local_user_id = normalize_local_user_id(payload.get("localUserID"))
        phone_number = normalize_mainland_phone(payload.get("phoneNumber"))
        if not local_user_id and not phone_number:
            raise ValueError("invalid_delete_request")

        deleted_users = 0
        deleted_usage_events = 0
        deleted_payments = 0
        deleted_sms_logs = 0

        with self._lock, self._connect() as connection:
            user_ids: List[str] = []
            if local_user_id:
                user_ids.append(local_user_id)

            if phone_number:
                rows = connection.execute(
                    "SELECT local_user_id FROM app_users WHERE phone_number = ?",
                    (phone_number,),
                ).fetchall()
                user_ids.extend(row["local_user_id"] for row in rows)

            user_ids = sorted(set(user_ids))
            for user_id in user_ids:
                deleted_usage_events += connection.execute(
                    "DELETE FROM usage_events WHERE local_user_id = ?",
                    (user_id,),
                ).rowcount
                deleted_payments += connection.execute(
                    "DELETE FROM payments WHERE local_user_id = ?",
                    (user_id,),
                ).rowcount
                deleted_users += connection.execute(
                    "DELETE FROM app_users WHERE local_user_id = ?",
                    (user_id,),
                ).rowcount

            if phone_number:
                deleted_sms_logs += connection.execute(
                    "DELETE FROM sms_logs WHERE phone_number = ?",
                    (phone_number,),
                ).rowcount

        return {
            "deletedUsers": deleted_users,
            "deletedUsageEvents": deleted_usage_events,
            "deletedPayments": deleted_payments,
            "deletedSmsLogs": deleted_sms_logs,
        }

    def _ensure_user_locked(self, connection: sqlite3.Connection, local_user_id: str, payload: dict) -> None:
        now = utc_now_iso()
        phone_number = normalize_mainland_phone(payload.get("phoneNumber"))
        connection.execute(
            """
            INSERT INTO app_users (local_user_id, phone_number, phone_masked, first_seen_at, last_seen_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(local_user_id) DO UPDATE SET
                phone_number = COALESCE(excluded.phone_number, app_users.phone_number),
                phone_masked = COALESCE(excluded.phone_masked, app_users.phone_masked),
                last_seen_at = excluded.last_seen_at
            """,
            (
                local_user_id,
                phone_number or None,
                masked_phone_number(phone_number) if phone_number else None,
                now,
                now,
            ),
        )


class AliyunSmsError(RuntimeError):
    def __init__(self, code: str, message: str, request_id: str = "") -> None:
        super().__init__(f"{code}: {message}" if message else code)
        self.code = code or "Unknown"
        self.message = message
        self.request_id = request_id


class AiCompanionProxyHandler(BaseHTTPRequestHandler):
    server_version = "AICompanionDevProxy/1.0"

    def do_GET(self) -> None:
        path = self.normalized_path
        if path in ("/admin", "/admin/"):
            self.handle_admin_page()
            return

        if path == "/api/admin/summary":
            if not self.require_admin_session():
                return
            self.send_json(200, {"data": self.proxy_config.admin_db.summary()})
            return

        if path == "/api/admin/users":
            if not self.require_admin_session():
                return
            parsed = urllib.parse.urlparse(self.path)
            params = urllib.parse.parse_qs(parsed.query)
            query = normalize_text(first_query_value(params, "q"), 80)
            limit = clamp_nonnegative_int(first_query_value(params, "limit"), default=100)
            offset = clamp_nonnegative_int(first_query_value(params, "offset"), default=0)
            self.send_json(200, self.proxy_config.admin_db.users(query=query, limit=limit, offset=offset))
            return

        if path.startswith("/api/admin/users/"):
            if not self.require_admin_session():
                return
            user_id = urllib.parse.unquote(path.removeprefix("/api/admin/users/"))
            detail = self.proxy_config.admin_db.user_detail(user_id)
            if detail is None:
                self.send_json(404, {"error": {"message": "User not found"}})
                return
            self.send_json(200, {"data": detail})
            return

        if self.path.rstrip("/") != "/health":
            self.send_json(404, {"error": {"message": "Not found"}})
            return

        config = self.proxy_config
        has_key = bool(resolve_api_key(config.api_key_env))
        sms_config = config.sms_config
        self.send_json(
            200,
            {
                "ok": True,
                "upstream": config.upstream,
                "api_key_env": config.api_key_env,
                "api_key_available": has_key,
                "sms_config_available": sms_config.is_configured,
                "sms_sign_name_available": bool(sms_config.sign_name),
                "sms_template_code_available": bool(sms_config.template_code),
                "admin_db_available": True,
                "admin_db_path": config.admin_database_path,
                "region_policy": DEFAULT_REGION_POLICY,
            },
        )

    def do_POST(self) -> None:
        path = self.normalized_path
        if path == "/admin/login":
            self.handle_admin_login()
            return

        if path == "/admin/logout":
            self.handle_admin_logout()
            return

        if path == "/api/app/users/sync":
            self.handle_app_user_sync()
            return

        if path == "/api/app/users/delete":
            self.handle_app_user_delete()
            return

        if path == "/api/app/usage":
            self.handle_app_usage()
            return

        if path == "/api/app/purchases":
            self.handle_app_purchase()
            return

        if path == "/auth/sms/send":
            self.handle_sms_send()
            return

        if path == "/auth/sms/verify":
            self.handle_sms_verify()
            return

        if path not in ("/chat/completions", "/v1/chat/completions"):
            self.send_json(404, {"error": {"message": "Not found"}})
            return

        config = self.proxy_config
        api_key = resolve_api_key(config.api_key_env)
        if not api_key:
            self.send_json(
                500,
                {
                    "error": {
                        "message": f"Missing {config.api_key_env} on this Mac.",
                        "type": "missing_api_key",
                    }
                },
            )
            return

        try:
            content_length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.send_json(400, {"error": {"message": "Invalid Content-Length."}})
            return

        if content_length <= 0:
            self.send_json(400, {"error": {"message": "Empty request body."}})
            return

        if content_length > MAX_REQUEST_BYTES:
            self.send_json(413, {"error": {"message": "Request body too large."}})
            return

        raw_body = self.rfile.read(content_length)
        if not is_valid_chat_payload(raw_body):
            self.send_json(400, {"error": {"message": "Invalid chat completions JSON payload."}})
            return

        try:
            body = normalize_chat_payload_for_upstream(raw_body, config.upstream)
            status, headers, response_body, attempts, elapsed_ms = forward_with_retries(body, api_key, config)
            self.log_message(
                "forwarded %s -> %s in %sms after %s attempt(s)",
                path,
                status,
                elapsed_ms,
                attempts,
            )
            self.send_response(status)
            self.send_header("Content-Type", headers.get("Content-Type", "application/json"))
            self.send_header("Content-Length", str(len(response_body)))
            self.end_headers()
            self.wfile.write(response_body)
        except urllib.error.HTTPError as error:
            response_body = error.read()
            self.send_response(error.code)
            self.send_header("Content-Type", error.headers.get("Content-Type", "application/json"))
            self.send_header("Content-Length", str(len(response_body)))
            self.end_headers()
            self.wfile.write(response_body)
        except Exception as exception:
            self.send_json(
                502,
                {
                    "error": {
                        "message": f"Upstream request failed: {exception}",
                        "type": "upstream_error",
                    }
                },
            )

    def handle_sms_send(self) -> None:
        payload = self.read_json_body(MAX_AUTH_REQUEST_BYTES)
        if payload is None:
            return

        phone_number = normalize_mainland_phone(payload.get("phoneNumber"))
        if not phone_number:
            self.send_json(400, {"error": {"message": "请输入正确的手机号。", "type": "invalid_phone"}})
            return

        client_ip = self.client_ip
        allowed, reason = SMS_VERIFICATION_STORE.check_send_allowed(phone_number, client_ip)
        if not allowed:
            self.send_json(
                429,
                {
                    "error": {
                        "message": sms_rate_limit_message(reason),
                        "type": reason,
                        "cooldownSeconds": SMS_RESEND_COOLDOWN_SECONDS,
                    }
                },
            )
            return

        sms_config = self.proxy_config.sms_config
        if not sms_config.is_configured:
            self.send_json(500, {"error": {"message": "短信服务暂未配置完成。", "type": "missing_sms_config"}})
            return

        code = f"{SMS_CODE_RANDOM.randrange(0, 1_000_000):06d}"
        try:
            send_aliyun_sms(phone_number, code, sms_config)
            SMS_VERIFICATION_STORE.record_send(phone_number, client_ip, code, sms_config.access_key_secret)
            self.record_sms_log_safely(phone_number, "sent")
            self.log_message("sms code sent to %s", masked_phone_number(phone_number))
            self.send_json(
                200,
                {
                    "ok": True,
                    "expiresIn": SMS_CODE_TTL_SECONDS,
                    "cooldownSeconds": SMS_RESEND_COOLDOWN_SECONDS,
                },
            )
        except AliyunSmsError as exception:
            self.log_sms_failure(phone_number, exception)
            self.record_sms_log_safely(phone_number, "failed", exception.code, exception.message)
            self.send_json(
                502,
                {
                    "error": {
                        "message": "验证码暂时没有发送成功，请稍后再试。",
                        "type": "sms_send_failed",
                        "providerCode": exception.code,
                    }
                },
            )
        except Exception as exception:
            self.log_message("sms send failed for %s: %s", masked_phone_number(phone_number), exception)
            self.record_sms_log_safely(phone_number, "failed", "Exception", str(exception))
            self.send_json(502, {"error": {"message": "验证码暂时没有发送成功，请稍后再试。", "type": "sms_send_failed"}})

    def handle_sms_verify(self) -> None:
        payload = self.read_json_body(MAX_AUTH_REQUEST_BYTES)
        if payload is None:
            return

        phone_number = normalize_mainland_phone(payload.get("phoneNumber"))
        code = normalize_sms_code(payload.get("code"))
        if not phone_number:
            self.send_json(400, {"error": {"message": "请输入正确的手机号。", "type": "invalid_phone"}})
            return
        if not code:
            self.send_json(400, {"error": {"message": "请输入 6 位验证码。", "type": "invalid_code"}})
            return

        sms_config = self.proxy_config.sms_config
        if not sms_config.access_key_secret:
            self.send_json(500, {"error": {"message": "短信服务暂未配置完成。", "type": "missing_sms_config"}})
            return

        if not SMS_VERIFICATION_STORE.verify(phone_number, code, sms_config.access_key_secret):
            self.send_json(401, {"error": {"message": "验证码不正确或已过期。", "type": "invalid_or_expired_code"}})
            return

        self.log_message("sms code verified for %s", masked_phone_number(phone_number))
        self.send_json(
            200,
            {
                "ok": True,
                "phoneNumber": phone_number,
                "loggedInAt": dt.datetime.now(dt.timezone.utc).isoformat().replace("+00:00", "Z"),
            },
        )

    def handle_admin_page(self) -> None:
        if self.is_admin_session_valid:
            self.send_html(200, ADMIN_DASHBOARD_HTML)
        else:
            self.send_html(200, admin_login_html(error=""))

    def handle_admin_login(self) -> None:
        fields = self.read_form_body(MAX_AUTH_REQUEST_BYTES)
        if fields is None:
            return

        username = fields.get("username", "").strip() or "admin"
        password = fields.get("password", "")
        if self.verify_admin_credentials(username, password):
            self.send_response(303)
            self.send_header("Location", "/admin/")
            self.send_header("Set-Cookie", self.make_admin_session_cookie(username))
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        self.send_html(401, admin_login_html(error="管理员密码不正确。"))

    def handle_admin_logout(self) -> None:
        self.send_response(303)
        self.send_header("Location", "/admin/")
        self.send_header("Set-Cookie", clear_admin_session_cookie())
        self.send_header("Content-Length", "0")
        self.end_headers()

    def handle_app_user_sync(self) -> None:
        payload = self.read_json_body(MAX_APP_EVENT_REQUEST_BYTES)
        if payload is None:
            return

        try:
            user = self.proxy_config.admin_db.upsert_user(payload)
            self.send_json(200, {"ok": True, "data": user})
        except ValueError as exception:
            self.send_json(400, {"error": {"message": str(exception)}})

    def handle_app_user_delete(self) -> None:
        payload = self.read_json_body(MAX_APP_EVENT_REQUEST_BYTES)
        if payload is None:
            return

        try:
            result = self.proxy_config.admin_db.delete_user_data(payload)
            self.send_json(200, {"ok": True, "data": result})
        except ValueError as exception:
            self.send_json(400, {"error": {"message": str(exception)}})

    def handle_app_usage(self) -> None:
        payload = self.read_json_body(MAX_APP_EVENT_REQUEST_BYTES)
        if payload is None:
            return

        try:
            user = self.proxy_config.admin_db.record_usage(payload)
            self.send_json(200, {"ok": True, "data": user})
        except ValueError as exception:
            self.send_json(400, {"error": {"message": str(exception)}})

    def handle_app_purchase(self) -> None:
        payload = self.read_json_body(MAX_APP_EVENT_REQUEST_BYTES)
        if payload is None:
            return

        try:
            user = self.proxy_config.admin_db.record_purchase(payload)
            self.send_json(200, {"ok": True, "data": user})
        except ValueError as exception:
            self.send_json(400, {"error": {"message": str(exception)}})

    def verify_admin_credentials(self, username: str, password: str) -> bool:
        config = self.proxy_config
        if not hmac.compare_digest(username, config.admin_username):
            return False
        if not password:
            return False
        if config.admin_password_hash:
            return verify_admin_password(password, config.admin_password_hash)
        raw_password = resolve_secret(config.admin_password_env)
        return bool(raw_password) and hmac.compare_digest(password, raw_password)

    @property
    def is_admin_session_valid(self) -> bool:
        cookies = parse_cookie_header(self.headers.get("Cookie", ""))
        token = cookies.get(ADMIN_SESSION_COOKIE_NAME, "")
        return verify_admin_session_token(
            token,
            username=self.proxy_config.admin_username,
            secret=self.proxy_config.admin_session_secret,
        )

    def require_admin_session(self) -> bool:
        if self.is_admin_session_valid:
            return True
        self.send_json(401, {"error": {"message": "Unauthorized"}})
        return False

    def make_admin_session_cookie(self, username: str) -> str:
        token = make_admin_session_token(username, self.proxy_config.admin_session_secret)
        return (
            f"{ADMIN_SESSION_COOKIE_NAME}={token}; "
            f"Max-Age={ADMIN_SESSION_TTL_SECONDS}; Path=/; HttpOnly; SameSite=Lax"
        )

    @property
    def normalized_path(self) -> str:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path or "/"
        if len(path) > 1 and path.endswith("/"):
            return path.rstrip("/")
        return path

    def log_sms_failure(self, phone_number: str, exception: AliyunSmsError) -> None:
        self.log_message(
            "aliyun sms failed for %s: code=%s request_id=%s message=%s",
            masked_phone_number(phone_number),
            exception.code,
            exception.request_id or "-",
            exception.message or "-",
        )
        print(
            "aliyun_sms_failed "
            f"phone={masked_phone_number(phone_number)} "
            f"code={exception.code} "
            f"request_id={exception.request_id or '-'} "
            f"message={exception.message or '-'}",
            file=sys.stderr,
            flush=True,
        )

    def record_sms_log_safely(self, phone_number: str, status: str, provider_code: str = "", message: str = "") -> None:
        try:
            self.proxy_config.admin_db.record_sms_log(phone_number, status, provider_code, message)
        except Exception as exception:
            self.log_message("admin sms log write skipped: %s", exception)

    @property
    def proxy_config(self) -> ProxyConfig:
        return self.server.proxy_config  # type: ignore[attr-defined]

    @property
    def client_ip(self) -> str:
        forwarded_for = self.headers.get("X-Forwarded-For", "")
        if forwarded_for:
            return forwarded_for.split(",")[0].strip()
        return self.client_address[0]

    def read_json_body(self, max_bytes: int) -> Optional[dict]:
        try:
            content_length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.send_json(400, {"error": {"message": "Invalid Content-Length."}})
            return None

        if content_length <= 0:
            self.send_json(400, {"error": {"message": "Empty request body."}})
            return None
        if content_length > max_bytes:
            self.send_json(413, {"error": {"message": "Request body too large."}})
            return None

        raw_body = self.rfile.read(content_length)
        try:
            payload = json.loads(raw_body.decode("utf-8"))
        except Exception:
            self.send_json(400, {"error": {"message": "Invalid JSON payload."}})
            return None

        if not isinstance(payload, dict):
            self.send_json(400, {"error": {"message": "Invalid JSON payload."}})
            return None

        return payload

    def read_form_body(self, max_bytes: int) -> Optional[dict]:
        try:
            content_length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.send_html(400, "Invalid Content-Length.")
            return None
        if content_length <= 0 or content_length > max_bytes:
            self.send_html(400, "Invalid form body.")
            return None

        raw_body = self.rfile.read(content_length).decode("utf-8", errors="replace")
        fields = urllib.parse.parse_qs(raw_body, keep_blank_values=True)
        return {key: values[-1] if values else "" for key, values in fields.items()}

    def send_json(self, status: int, payload: dict) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_html(self, status: int, body_text: str) -> None:
        body = body_text.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def utc_now_iso() -> str:
    return dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def normalize_local_user_id(raw_value: object) -> str:
    if not isinstance(raw_value, str):
        return ""
    value = raw_value.strip()
    return value if LOCAL_USER_ID_PATTERN.match(value) else ""


def normalize_text(raw_value: object, max_length: int) -> str:
    if raw_value is None:
        return ""
    value = str(raw_value).strip()
    if len(value) > max_length:
        return value[:max_length]
    return value


def clamp_nonnegative_int(raw_value: object, default: int = 0) -> int:
    try:
        value = int(raw_value)
    except (TypeError, ValueError):
        value = default
    return max(0, value)


def first_query_value(params: dict, name: str) -> str:
    values = params.get(name, [])
    if not values:
        return ""
    return str(values[-1])


def row_to_user_summary(row: sqlite3.Row) -> dict:
    return {
        "localUserID": row["local_user_id"],
        "phoneMasked": row["phone_masked"] or "",
        "nickname": row["nickname"] or "",
        "personaID": row["persona_id"] or "",
        "profileConfigured": bool(row["profile_configured"]),
        "relationshipStage": row["relationship_stage"] or "",
        "membershipProductID": row["membership_product_id"] or "",
        "membershipLabel": row["membership_label"] or "",
        "membershipStatus": row["membership_status"] or "free",
        "membershipExpiresAt": row["membership_expires_at"] or "",
        "lifetimeCny": float(row["lifetime_cny"] or 0),
        "textMessageCount": int(row["text_message_count"] or 0),
        "companionReplyCount": int(row["companion_reply_count"] or 0),
        "voiceCallCount": int(row["voice_call_count"] or 0),
        "videoCallCount": int(row["video_call_count"] or 0),
        "voiceCallSeconds": int(row["voice_call_seconds"] or 0),
        "videoCallSeconds": int(row["video_call_seconds"] or 0),
        "firstSeenAt": row["first_seen_at"],
        "lastSeenAt": row["last_seen_at"],
    }


def product_amount_cny(product_id: str) -> float:
    if product_id == "zhixia.vip.yearly":
        return 198.0
    if product_id == "zhixia.vip.monthly":
        return 28.0
    return 0.0


def membership_label_for_product(product_id: str) -> str:
    if product_id == "zhixia.vip.yearly":
        return "年度会员"
    if product_id == "zhixia.vip.monthly":
        return "月度会员"
    return "会员已开通"


def hash_admin_password(password: str, iterations: int = 210_000) -> str:
    salt = secrets.token_urlsafe(18)
    digest = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt.encode("utf-8"), iterations)
    encoded_digest = base64.urlsafe_b64encode(digest).decode("ascii").rstrip("=")
    return f"pbkdf2_sha256${iterations}${salt}${encoded_digest}"


def verify_admin_password(password: str, stored_hash: str) -> bool:
    match = ADMIN_PASSWORD_HASH_PATTERN.match(stored_hash)
    if not match:
        return False
    iterations = int(match.group(1))
    salt = match.group(2)
    expected = match.group(3)
    digest = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt.encode("utf-8"), iterations)
    encoded_digest = base64.urlsafe_b64encode(digest).decode("ascii").rstrip("=")
    return hmac.compare_digest(encoded_digest, expected)


def make_admin_session_token(username: str, secret: str) -> str:
    issued_at = int(time.time())
    payload = {
        "u": username,
        "iat": issued_at,
        "exp": issued_at + ADMIN_SESSION_TTL_SECONDS,
        "nonce": secrets.token_urlsafe(12),
    }
    payload_bytes = json.dumps(payload, separators=(",", ":"), ensure_ascii=True).encode("utf-8")
    encoded_payload = base64.urlsafe_b64encode(payload_bytes).decode("ascii").rstrip("=")
    signature = sign_admin_session_payload(encoded_payload, secret)
    return f"{encoded_payload}.{signature}"


def verify_admin_session_token(token: str, username: str, secret: str) -> bool:
    if not token or not secret or "." not in token:
        return False
    encoded_payload, signature = token.rsplit(".", 1)
    if not hmac.compare_digest(signature, sign_admin_session_payload(encoded_payload, secret)):
        return False
    try:
        padded_payload = encoded_payload + "=" * (-len(encoded_payload) % 4)
        payload = json.loads(base64.urlsafe_b64decode(padded_payload.encode("ascii")).decode("utf-8"))
    except Exception:
        return False
    return (
        payload.get("u") == username
        and isinstance(payload.get("exp"), int)
        and int(payload["exp"]) >= int(time.time())
    )


def sign_admin_session_payload(encoded_payload: str, secret: str) -> str:
    digest = hmac.new(secret.encode("utf-8"), encoded_payload.encode("ascii"), hashlib.sha256).digest()
    return base64.urlsafe_b64encode(digest).decode("ascii").rstrip("=")


def parse_cookie_header(raw_cookie: str) -> dict:
    cookies = {}
    for item in raw_cookie.split(";"):
        if "=" not in item:
            continue
        key, value = item.split("=", 1)
        cookies[key.strip()] = value.strip()
    return cookies


def clear_admin_session_cookie() -> str:
    return f"{ADMIN_SESSION_COOKIE_NAME}=; Max-Age=0; Path=/; HttpOnly; SameSite=Lax"


def admin_login_html(error: str = "") -> str:
    error_html = f"<p class=\"error\">{html.escape(error)}</p>" if error else ""
    return f"""<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>知夏后台登录</title>
  <style>
    :root {{ color-scheme: light; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }}
    body {{ min-height: 100vh; margin: 0; display: grid; place-items: center; background: linear-gradient(135deg, #f9e7ef, #efe7ff 55%, #eaf6ff); color: #211821; }}
    main {{ width: min(420px, calc(100vw - 32px)); padding: 28px; border-radius: 22px; background: rgba(255,255,255,.78); box-shadow: 0 24px 80px rgba(77, 52, 80, .18); backdrop-filter: blur(18px); }}
    h1 {{ margin: 0 0 8px; font-size: 26px; }}
    p {{ margin: 0 0 22px; color: #6c5c6b; line-height: 1.5; }}
    label {{ display: block; margin: 16px 0 8px; font-weight: 700; }}
    input {{ box-sizing: border-box; width: 100%; height: 48px; border-radius: 12px; border: 1px solid rgba(62,49,61,.18); padding: 0 14px; font-size: 16px; background: rgba(255,255,255,.86); }}
    button {{ width: 100%; height: 48px; margin-top: 22px; border: 0; border-radius: 12px; background: linear-gradient(135deg, #f34c8f, #9167ff); color: white; font-size: 16px; font-weight: 800; cursor: pointer; }}
    .error {{ color: #b3261e; margin: 12px 0 0; }}
  </style>
</head>
<body>
  <main>
    <h1>知夏后台</h1>
    <p>这里只展示用户、会员、充值和使用次数统计，不保存聊天全文。</p>
    <form method="post" action="/admin/login">
      <label for="username">管理员账号</label>
      <input id="username" name="username" autocomplete="username" value="admin">
      <label for="password">管理员密码</label>
      <input id="password" name="password" type="password" autocomplete="current-password" autofocus>
      {error_html}
      <button type="submit">登录后台</button>
    </form>
  </main>
</body>
</html>"""


ADMIN_DASHBOARD_HTML = """<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>知夏运营后台</title>
  <style>
    :root { color-scheme: light; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; background: #faf7fb; color: #241b25; }
    body { margin: 0; }
    header { display: flex; align-items: center; justify-content: space-between; padding: 22px 28px; border-bottom: 1px solid rgba(50,40,51,.08); background: rgba(255,255,255,.86); position: sticky; top: 0; backdrop-filter: blur(14px); z-index: 5; }
    h1 { margin: 0; font-size: 24px; }
    main { padding: 24px 28px 40px; }
    .logout { border: 0; background: #241b25; color: #fff; border-radius: 10px; padding: 10px 14px; font-weight: 700; cursor: pointer; }
    .grid { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 14px; margin-bottom: 20px; }
    .card { background: #fff; border: 1px solid rgba(50,40,51,.08); border-radius: 14px; padding: 16px; box-shadow: 0 12px 32px rgba(70, 50, 74, .06); }
    .label { color: #7b6d7c; font-size: 13px; }
    .value { margin-top: 8px; font-size: 28px; font-weight: 850; }
    .toolbar { display: flex; gap: 10px; margin: 18px 0; }
    input { height: 40px; min-width: 260px; border-radius: 10px; border: 1px solid rgba(50,40,51,.14); padding: 0 12px; font-size: 15px; background: #fff; }
    .search { height: 40px; border: 0; border-radius: 10px; padding: 0 16px; background: linear-gradient(135deg, #f34c8f, #9167ff); color: #fff; font-weight: 800; cursor: pointer; }
    table { width: 100%; border-collapse: collapse; background: #fff; border-radius: 14px; overflow: hidden; box-shadow: 0 12px 32px rgba(70, 50, 74, .06); }
    th, td { text-align: left; padding: 13px 12px; border-bottom: 1px solid rgba(50,40,51,.08); font-size: 14px; white-space: nowrap; }
    th { color: #706272; background: #fff7fb; font-size: 12px; }
    tr:hover td { background: #fffafd; }
    .empty, .muted { color: #7b6d7c; }
    .detail { margin-top: 18px; white-space: pre-wrap; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; color: #423743; }
    @media (max-width: 900px) {
      .grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
      main { padding: 18px; overflow-x: auto; }
    }
  </style>
</head>
<body>
  <header>
    <div>
      <h1>知夏运营后台</h1>
      <div class="muted">用户、会员、充值与使用次数统计；不保存聊天全文。</div>
    </div>
    <form method="post" action="/admin/logout"><button class="logout" type="submit">退出</button></form>
  </header>
  <main>
    <section class="grid" id="summary"></section>
    <section class="toolbar">
      <input id="q" placeholder="搜索手机号、昵称、用户ID">
      <button class="search" id="search" type="button">搜索</button>
    </section>
    <table>
      <thead>
        <tr>
          <th>用户</th><th>手机号</th><th>角色</th><th>会员</th><th>累计充值</th>
          <th>文字</th><th>AI回复</th><th>语音</th><th>视频</th><th>最近活跃</th>
        </tr>
      </thead>
      <tbody id="users"><tr><td class="empty" colspan="10">加载中...</td></tr></tbody>
    </table>
    <pre class="detail" id="detail"></pre>
  </main>
  <script>
    const summaryEl = document.getElementById('summary');
    const usersEl = document.getElementById('users');
    const detailEl = document.getElementById('detail');
    const qEl = document.getElementById('q');
    const labels = [
      ['totalUsers', '总用户'], ['premiumUsers', '会员用户'], ['lifetimeCny', '累计充值(元)'], ['textMessages', '用户文字'],
      ['companionReplies', 'AI回复'], ['voiceCalls', '语音通话'], ['videoCalls', '视频通话'], ['smsFailures24h', '24小时短信失败']
    ];
    function fmt(value) {
      if (typeof value === 'number') return Number.isInteger(value) ? String(value) : value.toFixed(2);
      return value || '-';
    }
    function esc(value) {
      return String(value ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
    }
    async function loadSummary() {
      const res = await fetch('/api/admin/summary');
      if (!res.ok) location.reload();
      const payload = await res.json();
      summaryEl.innerHTML = labels.map(([key, label]) => `<div class="card"><div class="label">${label}</div><div class="value">${fmt(payload.data[key])}</div></div>`).join('');
    }
    async function loadUsers() {
      const query = encodeURIComponent(qEl.value.trim());
      const res = await fetch(`/api/admin/users?limit=120&q=${query}`);
      if (!res.ok) location.reload();
      const payload = await res.json();
      const rows = payload.data || [];
      if (!rows.length) {
        usersEl.innerHTML = '<tr><td class="empty" colspan="10">暂无用户数据</td></tr>';
        return;
      }
      usersEl.innerHTML = rows.map(user => `
        <tr data-id="${esc(user.localUserID)}">
          <td>${esc(user.nickname || user.localUserID)}</td>
          <td>${esc(user.phoneMasked)}</td>
          <td>${esc(user.personaID)}</td>
          <td>${esc(user.membershipLabel || user.membershipStatus)}</td>
          <td>${fmt(user.lifetimeCny)}</td>
          <td>${fmt(user.textMessageCount)}</td>
          <td>${fmt(user.companionReplyCount)}</td>
          <td>${fmt(user.voiceCallCount)}</td>
          <td>${fmt(user.videoCallCount)}</td>
          <td>${esc(user.lastSeenAt)}</td>
        </tr>`).join('');
    }
    usersEl.addEventListener('click', async event => {
      const row = event.target.closest('tr[data-id]');
      if (!row) return;
      const res = await fetch(`/api/admin/users/${encodeURIComponent(row.dataset.id)}`);
      const payload = await res.json();
      detailEl.textContent = JSON.stringify(payload.data, null, 2);
    });
    document.getElementById('search').addEventListener('click', loadUsers);
    qEl.addEventListener('keydown', event => { if (event.key === 'Enter') loadUsers(); });
    loadSummary();
    loadUsers();
  </script>
</body>
</html>"""


def is_valid_chat_payload(body: bytes) -> bool:
    try:
        payload = json.loads(body.decode("utf-8"))
    except Exception:
        return False

    if not isinstance(payload, dict):
        return False

    messages = payload.get("messages")
    return isinstance(messages, list) and len(messages) > 0


def normalize_chat_payload_for_upstream(body: bytes, upstream: str) -> bytes:
    """Keep older app payloads compatible with MiniMax's mainland chat endpoint."""
    if "minimaxi.com" not in upstream:
        return body

    payload = json.loads(body.decode("utf-8"))
    payload.pop("thinking", None)

    model = str(payload.get("model", "")).strip()
    if not model or model.lower().startswith("deepseek"):
        payload["model"] = DEFAULT_MINIMAX_MODEL

    return json.dumps(payload, ensure_ascii=False).encode("utf-8")


def forward_with_retries(
    body: bytes,
    api_key: str,
    config: ProxyConfig,
) -> Tuple[int, object, bytes, int, int]:
    started_at = time.monotonic()
    last_exception: Optional[Exception] = None
    for attempt in range(1, TRANSIENT_UPSTREAM_ATTEMPTS + 1):
        request = urllib.request.Request(
            config.upstream,
            data=body,
            method="POST",
            headers={
                "Content-Type": "application/json",
                "Authorization": f"Bearer {api_key}",
                "Connection": "close",
            },
        )

        try:
            with urllib.request.urlopen(request, timeout=config.timeout_seconds) as response:
                elapsed_ms = int((time.monotonic() - started_at) * 1000)
                return response.status, response.headers, response.read(), attempt, elapsed_ms
        except urllib.error.HTTPError:
            raise
        except TRANSIENT_UPSTREAM_ERRORS as exception:
            last_exception = exception
            if attempt >= TRANSIENT_UPSTREAM_ATTEMPTS:
                break

            time.sleep(0.35 * attempt)

    assert last_exception is not None
    raise last_exception


TRANSIENT_UPSTREAM_ERRORS = (
    TimeoutError,
    ConnectionError,
    OSError,
    socket.timeout,
    http.client.HTTPException,
    urllib.error.URLError,
)


def resolve_api_key(environment_variable_name: str) -> str:
    return resolve_secret(environment_variable_name)


def resolve_secret(environment_variable_name: str) -> str:
    value = os.environ.get(environment_variable_name, "").strip()
    if value:
        return value

    if sys.platform != "darwin":
        return ""

    try:
        result = subprocess.run(
            ["/bin/launchctl", "getenv", environment_variable_name],
            check=False,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            universal_newlines=True,
            timeout=1.5,
        )
        return result.stdout.strip() if result.returncode == 0 else ""
    except Exception:
        return ""


def normalize_mainland_phone(raw_value: object) -> str:
    if not isinstance(raw_value, str):
        return ""

    digits = "".join(ch for ch in raw_value if ch.isdigit())
    if digits.startswith("86") and len(digits) == 13:
        digits = digits[2:]
    if not MAINLAND_PHONE_PATTERN.match(digits):
        return ""
    return digits


def normalize_sms_code(raw_value: object) -> str:
    if not isinstance(raw_value, str):
        return ""

    digits = "".join(ch for ch in raw_value if ch.isdigit())
    return digits if len(digits) == 6 else ""


def masked_phone_number(phone_number: str) -> str:
    if len(phone_number) < 7:
        return phone_number
    return f"{phone_number[:3]}****{phone_number[-4:]}"


def hash_sms_code(phone_number: str, code: str, secret: str) -> str:
    return hmac.new(
        secret.encode("utf-8"),
        f"{phone_number}:{code}".encode("utf-8"),
        hashlib.sha256,
    ).hexdigest()


def sms_rate_limit_message(reason: str) -> str:
    if reason == "too_soon":
        return "验证码发送太频繁，请稍后再试。"
    return "验证码请求次数过多，请稍后再试。"


def send_aliyun_sms(phone_number: str, code: str, config: AliyunSmsConfig) -> dict:
    params = {
        "Action": "SendSms",
        "Version": "2017-05-25",
        "RegionId": config.region_id,
        "PhoneNumbers": phone_number,
        "SignName": config.sign_name,
        "TemplateCode": config.template_code,
        "TemplateParam": json.dumps({"code": code}, separators=(",", ":"), ensure_ascii=False),
        "Format": "JSON",
        "SignatureMethod": "HMAC-SHA1",
        "SignatureNonce": f"{current_time_ns()}-{SMS_CODE_RANDOM.randrange(100000, 999999)}",
        "SignatureVersion": "1.0",
        "AccessKeyId": config.access_key_id,
        "Timestamp": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    params["Signature"] = aliyun_rpc_signature("POST", params, config.access_key_secret)

    body = urllib.parse.urlencode(params).encode("utf-8")
    request = urllib.request.Request(
        config.endpoint,
        data=body,
        method="POST",
        headers={
            "Content-Type": "application/x-www-form-urlencoded",
            "Connection": "close",
        },
    )

    try:
        with urllib.request.urlopen(request, timeout=config.timeout_seconds) as response:
            response_body = response.read()
    except urllib.error.HTTPError as error:
        response_body = error.read()
        raise aliyun_sms_error_from_response(response_body, fallback_code=f"HTTP_{error.code}") from error

    payload = json.loads(response_body.decode("utf-8"))
    if payload.get("Code") != "OK":
        raise aliyun_sms_error_from_payload(payload)
    return payload


def aliyun_sms_error_from_response(response_body: bytes, fallback_code: str = "Unknown") -> AliyunSmsError:
    try:
        payload = json.loads(response_body.decode("utf-8"))
        if isinstance(payload, dict):
            return aliyun_sms_error_from_payload(payload, fallback_code=fallback_code)
    except Exception:
        pass

    return AliyunSmsError(fallback_code, "Aliyun SMS request failed")


def aliyun_sms_error_from_payload(payload: dict, fallback_code: str = "Unknown") -> AliyunSmsError:
    return AliyunSmsError(
        str(payload.get("Code") or fallback_code),
        str(payload.get("Message") or payload.get("Recommend") or ""),
        str(payload.get("RequestId") or ""),
    )


def current_time_ns() -> int:
    return int(time.time() * 1_000_000_000)


def aliyun_rpc_signature(method: str, params: dict, access_key_secret: str) -> str:
    canonicalized_query = "&".join(
        f"{aliyun_percent_encode(str(key))}={aliyun_percent_encode(str(params[key]))}"
        for key in sorted(params)
    )
    string_to_sign = (
        method.upper()
        + "&"
        + aliyun_percent_encode("/")
        + "&"
        + aliyun_percent_encode(canonicalized_query)
    )
    digest = hmac.new(
        (access_key_secret + "&").encode("utf-8"),
        string_to_sign.encode("utf-8"),
        hashlib.sha1,
    ).digest()
    return base64.b64encode(digest).decode("utf-8")


def aliyun_percent_encode(value: str) -> str:
    return urllib.parse.quote(value, safe="~")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Run the AI Companion local development AI proxy.")
    parser.add_argument("--hash-admin-password", metavar="PASSWORD", help="Print a PBKDF2 hash for the admin password and exit.")
    parser.add_argument("--host", default="0.0.0.0", help="Host to bind. Use 0.0.0.0 for iPhone testing.")
    parser.add_argument("--port", type=int, default=8787, help="Port to listen on.")
    parser.add_argument(
        "--upstream",
        default=DEFAULT_UPSTREAM,
        help="Chat completions upstream URL. Default is for mainland MiniMax keys.",
    )
    parser.add_argument("--api-key-env", default=DEFAULT_API_KEY_ENV, help="Environment variable containing provider API key.")
    parser.add_argument("--timeout", type=int, default=90, help="Upstream timeout in seconds.")
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    if args.hash_admin_password:
        print(hash_admin_password(args.hash_admin_password))
        return

    config = ProxyConfig(args.upstream, args.api_key_env, args.timeout)
    server = ThreadingHTTPServer((args.host, args.port), AiCompanionProxyHandler)
    server.proxy_config = config  # type: ignore[attr-defined]

    key_status = "found" if resolve_api_key(config.api_key_env) else "missing"
    print(f"AI Companion dev proxy listening on http://{args.host}:{args.port}")
    print(f"Upstream: {config.upstream}")
    print(f"Region policy: {DEFAULT_REGION_POLICY}")
    print(f"API key env: {config.api_key_env} ({key_status})")
    print(f"SMS config: {'ready' if config.sms_config.is_configured else 'missing'}")
    print("Health: /health")
    print("Chat:   /chat/completions")
    print("SMS:    /auth/sms/send, /auth/sms/verify")
    server.serve_forever()


if __name__ == "__main__":
    main()
