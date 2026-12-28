"""Convert AI Gateway end-user budgets back to the form that chart 0.16.6 and 0.16.7 read.

Chart 0.16.8 stores an end user under the ID that your app sends. Chart 0.16.7 stores a hash of that ID and
rejects any other value. This script writes the hashes back, so custom limits and current spend survive a rollback.

Run it before `helm rollback`, then run it again with `finish` after the rollback completes. See `upgrading.md`.
"""

import os
import sys
from uuid import UUID, uuid5

import psycopg

TABLES = ('logfire.gateway_spending_policy_overrides', 'logfire.gateway_policy_spend')
MIGRATIONS = ['store_gateway_end_user_id_as_segment', 'move_gateway_end_user_hash_segments']


def is_hash(segment: str) -> bool:
    try:
        parsed = UUID(segment)
    except ValueError:
        return False
    return parsed.version == 5 and str(parsed) == segment


finish = sys.argv[1:] == ['finish']

with psycopg.connect(os.environ['CRUD_PG_DSN']) as conn:
    conn.execute("SET LOCAL lock_timeout = '10s'")
    conn.execute(f'LOCK TABLE {", ".join(TABLES)} IN ACCESS EXCLUSIVE MODE')
    column = conn.execute(
        'SELECT format_type(atttypid, NULL) FROM pg_attribute'
        " WHERE attrelid = 'logfire.gateway_policy_spend'::regclass AND attname = 'segment_id'"
    ).fetchone()
    if column == ('uuid',):
        sys.exit('Nothing to do: the tables already have the 0.16.7 form.')

    end_users = conn.execute("""
        SELECT s.organization_id, s.segment_id, EXISTS (
            SELECT 1 FROM logfire.gateway_end_users u
            WHERE u.organization_id = s.organization_id AND u.end_user_id = s.segment_id
        )
        FROM (
            SELECT organization_id, attachment_id, segment_id FROM logfire.gateway_spending_policy_overrides
            UNION
            SELECT organization_id, attachment_id, segment_id FROM logfire.gateway_policy_spend
        ) s
        JOIN logfire.gateway_spending_policy_attachments a ON a.id = s.attachment_id AND a.segment_by = 'end_user'
    """).fetchall()
    # An app can use UUIDs as end-user IDs. Those are in `gateway_end_users`, and a hash is not.
    raw = {(org, segment) for org, segment, known in end_users if known or not is_hash(segment)}

    conn.execute('CREATE TEMP TABLE segment_map (org uuid, raw text, hash text) ON COMMIT DROP')
    with conn.cursor() as cursor:
        cursor.executemany(
            'INSERT INTO segment_map VALUES (%s, %s, %s)', [(org, value, str(uuid5(org, value))) for org, value in raw]
        )
    spend = conn.execute("""
        WITH moved AS (
            DELETE FROM logfire.gateway_policy_spend s
            USING segment_map m, logfire.gateway_spending_policy_attachments a
            WHERE s.organization_id = m.org AND s.segment_id = m.raw
                AND a.id = s.attachment_id AND a.segment_by = 'end_user'
            RETURNING s.*, m.hash
        )
        INSERT INTO logfire.gateway_policy_spend AS s
            (organization_id, attachment_id, rule_id, segment_id, scope_interval, spending_limit, spend)
        SELECT organization_id, attachment_id, rule_id, hash, scope_interval, spending_limit, spend FROM moved
        ON CONFLICT (attachment_id, rule_id, segment_id, scope_interval) DO UPDATE SET spend = s.spend + EXCLUDED.spend
    """).rowcount
    # The next upgrade can only convert users in this table. A user with a limit and no requests is not in it yet.
    conn.execute("""
        INSERT INTO logfire.gateway_end_users (organization_id, end_user_id, first_seen_at)
        SELECT DISTINCT m.org, m.raw, now()
        FROM segment_map m
        JOIN logfire.gateway_spending_policy_overrides o ON o.organization_id = m.org AND o.segment_id = m.raw
        ON CONFLICT DO NOTHING
    """)
    # When both forms of one limit exist, the raw ID holds the newer value.
    conn.execute("""
        DELETE FROM logfire.gateway_spending_policy_overrides old
        USING logfire.gateway_spending_policy_overrides new, segment_map m
        WHERE new.organization_id = m.org AND new.segment_id = m.raw AND old.segment_id = m.hash
            AND old.attachment_id = new.attachment_id AND old.rule_id = new.rule_id
    """)
    limits = conn.execute("""
        UPDATE logfire.gateway_spending_policy_overrides o SET segment_id = m.hash
        FROM segment_map m, logfire.gateway_spending_policy_attachments a
        WHERE o.organization_id = m.org AND o.segment_id = m.raw
            AND a.id = o.attachment_id AND a.segment_by = 'end_user'
    """).rowcount
    if finish:
        for table in TABLES:
            conn.execute(f'ALTER TABLE {table} ALTER COLUMN segment_id TYPE uuid USING segment_id::uuid')
        # The next upgrade must convert the rows again.
        conn.execute('DELETE FROM migrations.migrations WHERE name = ANY(%s)', [MIGRATIONS])

print(f'Converted {limits} custom limits and {spend} spend records.', 'Rollback finished.' if finish else '')
