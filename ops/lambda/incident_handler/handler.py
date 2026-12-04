"""CloudWatch alarm (via SNS) -> incident record in DynamoDB + full JSON report in S3.

Triggered on every alarm state change (ALARM and back to OK), so the table holds the
incident's whole timeline. Runs with LabRole; boto3 is provided by the Lambda runtime.
"""

from __future__ import annotations

import json
import os
import time
import uuid
from datetime import UTC, datetime

RETENTION_DAYS = 90


def build_incident(record: dict, now: datetime) -> dict:
    """Turn one SNS record carrying a CloudWatch alarm into an incident item."""
    sns = record["Sns"]
    try:
        alarm = json.loads(sns["Message"])
    except (TypeError, ValueError):  # a plain-text test message published by hand
        alarm = {"AlarmName": sns.get("Subject") or "manual", "NewStateValue": "INFO",
                 "NewStateReason": str(sns.get("Message", ""))}
    trigger = alarm.get("Trigger") or {}
    return {
        "id": str(uuid.uuid4()),
        "alarm": alarm.get("AlarmName", "unknown"),
        "state": alarm.get("NewStateValue", "UNKNOWN"),
        "previous_state": alarm.get("OldStateValue", "UNKNOWN"),
        "reason": alarm.get("NewStateReason", ""),
        "metric": f"{trigger.get('Namespace', '')}/{trigger.get('MetricName', '')}".strip("/"),
        "threshold": str(trigger.get("Threshold", "")),
        "changed_at": alarm.get("StateChangeTime", now.isoformat()),
        "recorded_at": now.isoformat(),
        "sns_message_id": sns.get("MessageId", ""),
        "expires_at": int(now.timestamp()) + RETENTION_DAYS * 86400,  # DynamoDB TTL
    }


def report_key(incident: dict, now: datetime) -> str:
    return f"incidents/{now:%Y/%m/%d}/{incident['alarm']}-{incident['state']}-{incident['id']}.json"


def handle(event: dict, table, s3, bucket: str, now: datetime) -> list[dict]:
    incidents = []
    for record in event.get("Records", []):
        incident = build_incident(record, now)
        key = report_key(incident, now)
        s3.put_object(Bucket=bucket, Key=key, ContentType="application/json",
                      Body=json.dumps({"incident": incident, "raw": record["Sns"]}, indent=2).encode())
        table.put_item(Item={**incident, "report": f"s3://{bucket}/{key}"})
        print(json.dumps({"event": "incident_recorded", "id": incident["id"],
                          "alarm": incident["alarm"], "state": incident["state"], "report": key}))
        incidents.append(incident)
    return incidents


def lambda_handler(event, context):
    import boto3  # imported here so the unit tests run without boto3

    table = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])
    s3 = boto3.client("s3")
    started = time.monotonic()
    incidents = handle(event, table, s3, os.environ["BUCKET"], datetime.now(UTC))
    return {"recorded": len(incidents), "ms": round((time.monotonic() - started) * 1000)}
