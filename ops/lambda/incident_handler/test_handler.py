"""Run: python3 -m pytest ops/lambda/incident_handler (no AWS, no boto3 needed)."""

import json
from datetime import UTC, datetime

from handler import handle

NOW = datetime(2026, 12, 3, 20, 0, tzinfo=UTC)
ALARM = {
    "AlarmName": "merchantpay-nodes-cpu-high", "NewStateValue": "ALARM", "OldStateValue": "OK",
    "NewStateReason": "Threshold Crossed: 2 datapoints [81.2, 79.9] > 75.0",
    "StateChangeTime": "2026-12-03T19:59:00.000+0000",
    "Trigger": {"Namespace": "AWS/EC2", "MetricName": "CPUUtilization", "Threshold": 75.0},
}


class FakeTable:
    def __init__(self):
        self.items = []

    def put_item(self, Item):
        self.items.append(Item)


class FakeS3:
    def __init__(self):
        self.objects = {}

    def put_object(self, Bucket, Key, Body, ContentType):
        self.objects[f"{Bucket}/{Key}"] = json.loads(Body)


def event(message, subject=None):
    return {"Records": [{"Sns": {"Message": message, "MessageId": "m-1", "Subject": subject}}]}


def test_alarm_becomes_an_incident_with_its_s3_report():
    table, s3 = FakeTable(), FakeS3()
    [incident] = handle(event(json.dumps(ALARM)), table, s3, "ops-bucket", NOW)
    assert incident["alarm"] == "merchantpay-nodes-cpu-high"
    assert incident["state"] == "ALARM" and incident["previous_state"] == "OK"
    assert incident["metric"] == "AWS/EC2/CPUUtilization" and incident["threshold"] == "75.0"
    item = table.items[0]
    assert item["report"].startswith("s3://ops-bucket/incidents/2026/12/03/merchantpay-nodes-cpu-high-ALARM-")
    report = s3.objects[item["report"].removeprefix("s3://")]
    assert report["incident"]["reason"].startswith("Threshold Crossed")
    assert item["expires_at"] == int(NOW.timestamp()) + 90 * 86400


def test_a_manual_text_message_is_recorded_not_dropped():
    table, s3 = FakeTable(), FakeS3()
    [incident] = handle(event("test from the console", subject="drill"), table, s3, "b", NOW)
    assert incident["alarm"] == "drill" and incident["state"] == "INFO"
    assert len(s3.objects) == 1


def test_every_record_of_a_batch_is_recorded():
    table, s3 = FakeTable(), FakeS3()
    batch = {"Records": event(json.dumps(ALARM))["Records"] * 3}
    assert len(handle(batch, table, s3, "b", NOW)) == 3
    assert len({i["id"] for i in table.items}) == 3
