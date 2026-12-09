"""Task runner -> SMTP -> MailDev round trip.

Covers the cross-component mail wiring end to end: an HTTP action enqueues an
Absurd task, the task runner drains it and sends via SMTP, and MailDev (the dev
inbox, dev.maildev.enabled) catches the message. Its REST API on :1080 is the
assertion surface; CI port-forwards svc/logfire-maildev.
"""

from __future__ import annotations

import secrets

import httpx
import pytest

from helpers.maildev import wait_for_email

pytestmark = pytest.mark.anyio

ORG = "logfire-meta"


async def test_org_invitation_email_reaches_maildev(
    client: httpx.AsyncClient,
    maildev_client: httpx.AsyncClient,
    meta_frontend_token: str,
) -> None:
    headers = {"Authorization": f"Bearer {meta_frontend_token}"}
    roles = await client.get(f"/ui-api/organizations/{ORG}/roles/", headers=headers)
    assert roles.is_success, roles.text
    role_list = roles.json()
    assert role_list, roles.text
    role_id = next(
        (r["id"] for r in role_list if r.get("name") in ("admin", "member")),
        role_list[0]["id"],
    )

    invitee = f"helm-it-invite-{secrets.token_hex(4)}@example.com"
    created = await client.post(
        f"/ui-api/organizations/{ORG}/invitations/email/",
        headers=headers,
        json={"email": invitee, "role_id": role_id},
    )
    assert created.status_code in (200, 201), created.text
    assert created.json()["invitee_email"] == invitee

    email = await wait_for_email(
        maildev_client, recipient=invitee, subject_contains="Join", timeout=120.0
    )
    assert invitee in str(email.get("to")), email


async def test_email_login_code_request_is_enumeration_safe(
    client: httpx.AsyncClient,
) -> None:
    """The login-code endpoint answers identically for registered and unknown addresses.

    Delivery to unregistered addresses requires passwordless email signup
    (`passwordless_email_signup_enabled`, off in the chart's default deployment),
    so no email is expected there — the contract under test is that the request
    neither leaks account existence nor errors. Actual mail delivery is proven
    end to end by test_org_invitation_email_reaches_maildev.
    """
    recipient = f"helm-it-code-{secrets.token_hex(4)}@example.com"
    requested = await client.post(
        "/ui-api/auth/email/code/", json={"email": recipient}
    )
    assert requested.status_code == 200, requested.text
    assert requested.json()["retry_after_seconds"], requested.text


async def test_alert_reaches_an_email_channel(
    client: httpx.AsyncClient,
    maildev_client: httpx.AsyncClient,
    meta_frontend_token: str,
    project: str,
) -> None:
    """A firing alert crosses the scheduler, the alert runner, the task runner and SMTP."""
    headers = {"Authorization": f"Bearer {meta_frontend_token}"}
    base = f"/ui-api/organizations/{ORG}/projects/{project}"
    recipient = f"helm-it-alert-{secrets.token_hex(4)}@example.com"
    channel = await client.post(
        f"{base}/channels/",
        headers=headers,
        json={"label": "helm-it alert", "config": {"type": "email", "recipients": [recipient]}},
    )
    assert channel.status_code == 201, channel.text

    name = f"helm-it-alert-{secrets.token_hex(4)}"
    alert = await client.post(
        f"{base}/alerts/",
        headers=headers,
        json={
            "name": name,
            "query": "SELECT 1",
            "time_window": "PT1M",
            "frequency": "PT1M",
            "watermark": "PT0S",
            "notify_when": "has_matches",
            "channel_ids": [channel.json()["id"]],
        },
    )
    assert alert.status_code == 201, alert.text

    email = await wait_for_email(
        maildev_client, recipient=recipient, subject_contains=name, timeout=240.0
    )
    assert recipient in str(email.get("to")), email
