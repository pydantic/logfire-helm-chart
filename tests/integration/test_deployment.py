from __future__ import annotations

import json
import os
import secrets
import subprocess

import pytest


def _cluster_target() -> tuple[str, str]:
    context = os.environ.get("LOGFIRE_TEST_KUBE_CONTEXT")
    namespace = os.environ.get("LOGFIRE_TEST_NAMESPACE")
    if not context or not namespace:
        pytest.skip("Deployment checks need the Kind runner's explicit context and namespace")
    return context, namespace


def test_disabled_autoscalers_use_requested_replicas() -> None:
    context, namespace = _cluster_target()
    result = subprocess.run(
        ["kubectl", "--context", context, "get", "deployment/logfire-ff-query-api", "-n", namespace, "-o", "json"],
        check=True,
        capture_output=True,
        text=True,
        timeout=30,
    )
    deployment = json.loads(result.stdout)
    assert deployment["spec"]["replicas"] == 2, deployment
    assert deployment["status"]["readyReplicas"] == 2, deployment


def test_post_deploy_migrations_job_and_retry_cronjob_succeed() -> None:
    """Verify the chart's post-deploy migrations Job succeeded and its retry CronJob runs cleanly."""
    context, namespace = _cluster_target()
    jobs_res = subprocess.run(
        [
            "kubectl",
            "--context",
            context,
            "get",
            "jobs",
            "-n",
            namespace,
            "-l",
            "app.kubernetes.io/component=logfire-backend-post-deploy-migrations",
            "-o",
            "json",
        ],
        check=True,
        capture_output=True,
        text=True,
        timeout=30,
    )
    jobs = json.loads(jobs_res.stdout)["items"]
    assert jobs, "Expected a logfire-backend-post-deploy-migrations Job in the release namespace"
    assert any((job.get("status") or {}).get("succeeded", 0) >= 1 for job in jobs), jobs

    retry_job = f"helm-it-post-deploy-retry-{secrets.token_hex(4)}"
    subprocess.run(
        [
            "kubectl",
            "--context",
            context,
            "create",
            "job",
            "--from=cronjob/logfire-backend-post-deploy-migrations-retry",
            retry_job,
            "-n",
            namespace,
        ],
        check=True,
        capture_output=True,
        text=True,
        timeout=30,
    )
    try:
        wait_res = subprocess.run(
            [
                "kubectl",
                "--context",
                context,
                "wait",
                "--for=condition=complete",
                f"job/{retry_job}",
                "-n",
                namespace,
                "--timeout=180s",
            ],
            capture_output=True,
            text=True,
            timeout=200,
            check=False,
        )
        assert wait_res.returncode == 0, f"{wait_res.stdout}\n{wait_res.stderr}"
    finally:
        subprocess.run(
            ["kubectl", "--context", context, "delete", f"job/{retry_job}", "-n", namespace, "--ignore-not-found"],
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )
