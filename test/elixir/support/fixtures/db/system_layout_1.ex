defmodule Hologram.Test.Fixtures.DB.SystemLayout1 do
  @moduledoc false

  # The statements v0.13.0 built the hologram_system tables with, for an oplog naming no entity
  # types: layout 1, the one a database claimed by it has. A copy, with the names and lock keys
  # written out, so that later changes to the running code can't change it.

  @spec statements() :: list(String.t())
  def statements do
    [
      """
      CREATE TYPE "hologram_system"."database_managed_by_$enum"
      AS ENUM ('migrations', 'reconciliation')
      """,
      """
      CREATE TABLE "hologram_system"."database" (
        "otp_app" text NOT NULL,
        "env" text NOT NULL,
        "managed_by" "hologram_system"."database_managed_by_$enum" NOT NULL,
        "system_schema_version" integer NOT NULL,
        "local_database_rebuild_seq" integer NOT NULL DEFAULT 0,
        "local_database_rebuild_enabled" boolean NOT NULL DEFAULT false
      )
      """,
      # Loading a data-only dump into a database that's already set up would add a second row, and
      # then there are two answers to whose database it is.
      """
      CREATE UNIQUE INDEX "database_$uidx" ON "hologram_system"."database" ((true))
      """,
      """
      ALTER TABLE "hologram_system"."database" REPLICA IDENTITY FULL
      """,
      """
      CREATE SEQUENCE "hologram_system"."migration_seq_$seq" AS integer
      """,
      """
      CREATE TABLE "hologram_system"."migration" (
        "version" bigint NOT NULL,
        "seq" integer NOT NULL
          DEFAULT pg_catalog.nextval('"hologram_system"."migration_seq_$seq"'::pg_catalog.regclass),
        "applied_at" timestamptz NOT NULL,
        "hologram_version" text NOT NULL,
        "source_code" text,
        "ops" jsonb NOT NULL,
        "data_model_digest" bytea NOT NULL,
        CONSTRAINT "migration_$pk" PRIMARY KEY ("version"),
        CONSTRAINT "migration_seq_$uidx" UNIQUE ("seq")
      )
      """,
      """
      ALTER SEQUENCE "hologram_system"."migration_seq_$seq"
      OWNED BY "hologram_system"."migration"."seq"
      """,
      """
      CREATE TABLE "hologram_system"."draft" (
        "ops" jsonb NOT NULL,
        "source_code" text,
        "applied_at" timestamptz NOT NULL,
        "hologram_version" text NOT NULL,
        "data_model_digest" bytea NOT NULL
      )
      """,
      """
      CREATE UNIQUE INDEX "draft_$uidx" ON "hologram_system"."draft" ((true))
      """,
      """
      ALTER TABLE "hologram_system"."draft" REPLICA IDENTITY FULL
      """,
      """
      CREATE SEQUENCE "hologram_system"."data_model_id_$seq" AS integer
      """,
      """
      CREATE TABLE "hologram_system"."data_model" (
        "id" integer NOT NULL
          DEFAULT pg_catalog.nextval('"hologram_system"."data_model_id_$seq"'::pg_catalog.regclass),
        "digest" bytea NOT NULL,
        "recorded_at" timestamptz NOT NULL,
        "hologram_version" text NOT NULL,
        "definition" jsonb NOT NULL,
        CONSTRAINT "data_model_$pk" PRIMARY KEY ("id"),
        CONSTRAINT "data_model_digest_$uidx" UNIQUE ("digest")
      )
      """,
      """
      ALTER SEQUENCE "hologram_system"."data_model_id_$seq"
      OWNED BY "hologram_system"."data_model"."id"
      """,
      # In the database, for whoever reads the table without this code.
      """
      COMMENT ON COLUMN "hologram_system"."data_model"."digest" IS
      'Calculated from the Elixir value of the data model, not from the JSON in definition, so hashing definition does not give it.'
      """,
      """
      CREATE TYPE "hologram_system"."oplog_op_$enum"
      AS ENUM ('create', 'update', 'delete', 'add_relationship', 'delete_relationship')
      """,
      """
      CREATE TYPE "hologram_system"."oplog_authority_$enum"
      AS ENUM ('rules', 'trust', 'outside_session', 'creator_grant', 'migration', 'framework')
      """,
      """
      CREATE TYPE "hologram_system"."oplog_entity_type_$enum" AS ENUM ()
      """,
      """
      CREATE SEQUENCE "hologram_system"."oplog_seq_$seq"
      """,
      # Every serial comes from here, so no save can hold one without holding the lock (see
      # `Hologram.DB.Oplog.serial_lock_key/0`). The lock is taken per serial because a rolled back
      # savepoint gives it up. A function call rather than a subquery, so that an update waiting
      # for a row's lock takes its serial again once it holds it.
      """
      CREATE FUNCTION "hologram_system"."next_oplog_seq"() RETURNS bigint
      LANGUAGE plpgsql VOLATILE AS $body$
      BEGIN
        PERFORM pg_catalog.pg_advisory_xact_lock_shared((-7797217468688855007)::bigint);
        RETURN pg_catalog.nextval('"hologram_system"."oplog_seq_$seq"'::pg_catalog.regclass);
      END
      $body$
      """,
      """
      CREATE TABLE "hologram_system"."oplog" (
        "seq" bigint NOT NULL DEFAULT "hologram_system"."next_oplog_seq"(),
        "transaction_id" xid8 NOT NULL DEFAULT pg_current_xact_id(),
        "written_at" timestamptz NOT NULL,
        "server_written_at" timestamptz NOT NULL,
        "actor_id" uuid,
        "replica_id" uuid,
        "write_batch_seq" bigint,
        "job_type" "hologram_system"."oplog_entity_type_$enum",
        "job_id" uuid,
        "job_attempt" integer,
        "authority" "hologram_system"."oplog_authority_$enum" NOT NULL,
        "data_model_id" integer NOT NULL,
        "op" "hologram_system"."oplog_op_$enum" NOT NULL,
        "entity_type" "hologram_system"."oplog_entity_type_$enum" NOT NULL,
        "entity_id" uuid NOT NULL,
        "new_data" jsonb,
        "old_data" jsonb,
        CONSTRAINT "oplog_$pk" PRIMARY KEY ("seq"),
        CONSTRAINT "oplog_write_batch_$check"
          CHECK (num_nulls("replica_id", "write_batch_seq") IN (0, 2)),
        CONSTRAINT "oplog_job_$check"
          CHECK (num_nulls("job_type", "job_id", "job_attempt") IN (0, 3))
      )
      """,
      """
      ALTER SEQUENCE "hologram_system"."oplog_seq_$seq" OWNED BY "hologram_system"."oplog"."seq"
      """,
      """
      COMMENT ON COLUMN "hologram_system"."oplog"."transaction_id" IS
      'PostgreSQL''s ID of the transaction that wrote the row. It can repeat after a restore on another PostgreSQL server.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."oplog"."written_at" IS
      'When the writer made the change. The browser''s time for a change made there, also when it was offline, and the app server''s time for any other change and for cancelling a job.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."oplog"."server_written_at" IS
      'When the server made the change, by the app server''s clock.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."oplog"."replica_id" IS
      'The replica whose write batch made the change, as in write_batch. Empty for a change made outside a batch.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."oplog"."write_batch_seq" IS
      'The batch''s number among its replica''s batches, which is seq in write_batch. Empty for a change made outside a batch.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."oplog"."job_type" IS
      'The type of the job whose code made the change. Empty for a change made outside a job''s code, like Hologram''s own update when a job starts or ends.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."oplog"."job_id" IS
      'The ID of the job whose code made the change. Empty when job_type is.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."oplog"."job_attempt" IS
      'Which attempt of the job made the change, 1 for the first. Two attempts can overlap. Empty when job_type is.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."oplog"."new_data" IS
      'What the change wrote. All fields the app declared for a create, the changed fields for an update (none for one a migration made by dropping fields), relationship and target_id for an add_relationship. Empty for a delete and a delete_relationship. The entity''s ID and times are left out.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."oplog"."old_data" IS
      'What the change replaced or removed. All fields the app declared and the entity''s four times for a delete, the old values of the changed references for an update that changed any (for an update a migration made by filling fields, only the ones of to-ones it added or filled only where they held nil, which were nil), the values the dropped fields held for an update a migration made by dropping fields, relationship and target_id for a delete_relationship. Empty for a create and an add_relationship. The entity''s ID is left out.'
      """,
      # One row, which all nodes share, holding one of the sync tokens (see
      # `Hologram.DB.Oplog.sync_tokens_digest/0`). It's renewed when PostgreSQL may have lost
      # writes: after a crash, on a promoted standby, after a physical backup of a running server is
      # restored, or when Hologram finds a loss itself (see
      # `Hologram.DB.Oplog.rotate_sync_tokens_digest/1`). Hologram can't always tell whether writes
      # were lost, so it's also renewed when none were. A clean restart keeps it, and so does
      # restoring a physical backup of a cleanly stopped server, which starts with no recovery.
      # Refreshing the view below by hand is what changes the digest then.
      #
      # Unlogged for what that does to it: PostgreSQL empties it after recovery from a crash, and a
      # promoted standby holds it empty. Seeded here, so a first round has nothing to write.
      """
      CREATE UNLOGGED TABLE "hologram_system"."sync_token_renewed_on_write_loss" (
        "value" uuid NOT NULL DEFAULT gen_random_uuid()
      )
      """,
      """
      CREATE UNIQUE INDEX "sync_token_renewed_on_write_loss_$uidx"
      ON "hologram_system"."sync_token_renewed_on_write_loss" ((true))
      """,
      """
      INSERT INTO "hologram_system"."sync_token_renewed_on_write_loss" DEFAULT VALUES
      """,
      # One row holding another of the sync tokens (see `Hologram.DB.Oplog.sync_tokens_digest/0`).
      # It's renewed when a dump is restored, and not by a crash or the other restores, which the
      # one above is for.
      #
      # A materialized view for what a dump does with it: it carries the query and not the row, and
      # the restore runs the query again.
      """
      CREATE MATERIALIZED VIEW "hologram_system"."sync_token_renewed_on_dump_restore"
      AS SELECT gen_random_uuid() AS "value"
      """,
      """
      CREATE TYPE "hologram_system"."write_batch_status_$enum" AS ENUM ('confirmed', 'rejected')
      """,
      # A batch that isn't rejected has no rejection columns. A rejected one has a reason and none of
      # a confirmed one's columns, and its write index and its writes can be empty.
      """
      CREATE TABLE "hologram_system"."write_batch" (
        "id" uuid NOT NULL,
        "processed_at" timestamptz NOT NULL,
        "actor_id" uuid,
        "replica_id" uuid NOT NULL,
        "seq" bigint NOT NULL,
        "data_model_digest" bytea NOT NULL,
        "status" "hologram_system"."write_batch_status_$enum",
        "translation" jsonb,
        "untranslated_values" jsonb,
        "overridden_values" jsonb,
        "replacement_values" jsonb,
        "rejection_write_index" integer,
        "rejection_reason" text,
        "rejected_writes" jsonb,
        CONSTRAINT "write_batch_$pk" PRIMARY KEY ("id"),
        CONSTRAINT "write_batch_replica_id_seq_$uidx" UNIQUE ("replica_id", "seq"),
        CONSTRAINT "write_batch_status_$check" CHECK (
          CASE WHEN "status" = 'rejected'
            THEN "rejection_reason" IS NOT NULL
              AND num_nonnulls("translation", "untranslated_values", "overridden_values", "replacement_values") = 0
            ELSE num_nonnulls("rejection_write_index", "rejection_reason", "rejected_writes") = 0
          END
        )
      )
      """,
      """
      COMMENT ON COLUMN "hologram_system"."write_batch"."id" IS
      'The batch''s ID, the same when another replica sends the batch again.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."write_batch"."processed_at" IS
      'When the server processed the batch, by the app server''s clock.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."write_batch"."actor_id" IS
      'The user who sent the batch. Empty for a visitor, and for a user whose ID isn''t an entity ID.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."write_batch"."replica_id" IS
      'The replica that sent the batch, which is one browser''s copy of the data.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."write_batch"."seq" IS
      'The batch''s number among its replica''s batches, which is the order the replica sends them in.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."write_batch"."data_model_digest" IS
      'The data model the batch was made under, which can be older than the server''s.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."write_batch"."status" IS
      'confirmed or rejected. Empty only inside the transaction that applies the batch.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."write_batch"."translation" IS
      'How a batch from an older data model was rewritten for the current one.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."write_batch"."untranslated_values" IS
      'Values of a batch from an older data model that weren''t saved, because the current data model has no place for them.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."write_batch"."overridden_values" IS
      'Values that weren''t saved because the database kept what it had. For a delete that lost to a newer edit, the entity''s fields, with empty values unless it''s a role grant.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."write_batch"."replacement_values" IS
      'What the browser puts in place of its own values.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."write_batch"."rejection_write_index" IS
      'The position of the write the batch was rejected for. Empty when the reason is about the whole batch.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."write_batch"."rejection_reason" IS
      'Why the batch was rejected.'
      """,
      """
      COMMENT ON COLUMN "hologram_system"."write_batch"."rejected_writes" IS
      'The writes of a rejected batch as they arrived, without the rest of the message.'
      """,
      """
      CREATE TYPE "hologram_system"."reconciled_schema_object_kind_$enum"
      AS ENUM ('column', 'constraint', 'enum', 'index', 'table')
      """,
      """
      CREATE TABLE "hologram_system"."reconciled_schema_object" (
        "kind" "hologram_system"."reconciled_schema_object_kind_$enum" NOT NULL,
        "table_name" text,
        "name" text NOT NULL,
        CONSTRAINT "reconciled_schema_object_kind_table_name_name_$uidx"
          UNIQUE NULLS NOT DISTINCT ("kind", "table_name", "name"),
        CONSTRAINT "reconciled_schema_object_table_name_$check"
          CHECK (("table_name" IS NULL) = ("kind" IN ('table', 'enum')))
      )
      """,
      """
      COMMENT ON COLUMN "hologram_system"."reconciled_schema_object"."table_name" IS
      'The table a column, a constraint or an index is on. Empty for a table and for an enum.'
      """,
      """
      ALTER TABLE "hologram_system"."reconciled_schema_object" REPLICA IDENTITY FULL
      """
    ]
  end
end
