/*
  Warnings:

  - You are about to drop the `notes` table. If the table is not empty, all the data it contains will be lost.

*/
-- DropForeignKey
ALTER TABLE "notes" DROP CONSTRAINT "notes_user_id_fkey";

-- DropTable
DROP TABLE "notes";

-- CreateTable
CREATE TABLE "calendar_sources" (
    "id" UUID NOT NULL,
    "user_id" UUID NOT NULL,
    "name" VARCHAR(100) NOT NULL,
    "kind" VARCHAR(32) NOT NULL DEFAULT 'outlook_desktop',
    "status" VARCHAR(16) NOT NULL DEFAULT 'active',
    "subject_mode" VARCHAR(16) NOT NULL DEFAULT 'generic',
    "generic_title" VARCHAR(100) NOT NULL DEFAULT 'Busy',
    "location_mode" VARCHAR(16) NOT NULL DEFAULT 'omit',
    "private_mode" VARCHAR(24) NOT NULL DEFAULT 'availability_only',
    "past_days" INTEGER NOT NULL DEFAULT 7,
    "future_days" INTEGER NOT NULL DEFAULT 60,
    "push_interval_minutes" INTEGER NOT NULL DEFAULT 480,
    "stale_after_hours" INTEGER NOT NULL DEFAULT 24,
    "destination_calendar_id" VARCHAR(255),
    "destination_calendar_name" VARCHAR(255),
    "last_snapshot_at" TIMESTAMPTZ,
    "last_complete_snapshot_at" TIMESTAMPTZ,
    "last_push_at" TIMESTAMPTZ,
    "last_push_status" VARCHAR(16),
    "created_at" TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updated_at" TIMESTAMPTZ NOT NULL,

    CONSTRAINT "calendar_sources_pkey" PRIMARY KEY ("id")
);

-- CreateTable
CREATE TABLE "calendar_snapshots" (
    "id" UUID NOT NULL,
    "user_id" UUID NOT NULL,
    "source_id" UUID NOT NULL,
    "status" VARCHAR(16) NOT NULL,
    "complete" BOOLEAN NOT NULL,
    "window_start" TIMESTAMPTZ NOT NULL,
    "window_end" TIMESTAMPTZ NOT NULL,
    "received" INTEGER NOT NULL DEFAULT 0,
    "added" INTEGER NOT NULL DEFAULT 0,
    "updated" INTEGER NOT NULL DEFAULT 0,
    "deleted" INTEGER NOT NULL DEFAULT 0,
    "unchanged" INTEGER NOT NULL DEFAULT 0,
    "idempotency_key" VARCHAR(128),
    "client_name" VARCHAR(64),
    "client_version" VARCHAR(32),
    "error_code" VARCHAR(64),
    "created_at" TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "calendar_snapshots_pkey" PRIMARY KEY ("id")
);

-- CreateTable
CREATE TABLE "calendar_events" (
    "id" UUID NOT NULL,
    "user_id" UUID NOT NULL,
    "source_id" UUID NOT NULL,
    "external_id" VARCHAR(256) NOT NULL,
    "start" VARCHAR(40) NOT NULL,
    "end" VARCHAR(40) NOT NULL,
    "start_at" TIMESTAMPTZ NOT NULL,
    "end_at" TIMESTAMPTZ NOT NULL,
    "all_day" BOOLEAN NOT NULL DEFAULT false,
    "time_zone" VARCHAR(64),
    "subject" VARCHAR(250),
    "location" VARCHAR(200),
    "availability" VARCHAR(24) NOT NULL,
    "is_private" BOOLEAN NOT NULL DEFAULT false,
    "is_recurring" BOOLEAN NOT NULL DEFAULT false,
    "fingerprint" VARCHAR(64) NOT NULL,
    "first_seen_at" TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "last_seen_at" TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "deleted_at" TIMESTAMPTZ,
    "push_state" VARCHAR(16) NOT NULL DEFAULT 'pending',
    "google_calendar_id" VARCHAR(255),
    "google_event_id" VARCHAR(1024),
    "pushed_fingerprint" VARCHAR(64),
    "push_error_code" VARCHAR(64),
    "pushed_at" TIMESTAMPTZ,

    CONSTRAINT "calendar_events_pkey" PRIMARY KEY ("id")
);

-- CreateTable
CREATE TABLE "calendar_pushes" (
    "id" UUID NOT NULL,
    "user_id" UUID NOT NULL,
    "source_id" UUID NOT NULL,
    "trigger" VARCHAR(16) NOT NULL,
    "status" VARCHAR(16) NOT NULL,
    "created" INTEGER NOT NULL DEFAULT 0,
    "updated" INTEGER NOT NULL DEFAULT 0,
    "deleted" INTEGER NOT NULL DEFAULT 0,
    "failed" INTEGER NOT NULL DEFAULT 0,
    "error_code" VARCHAR(64),
    "job_id" VARCHAR(64),
    "started_at" TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "finished_at" TIMESTAMPTZ,

    CONSTRAINT "calendar_pushes_pkey" PRIMARY KEY ("id")
);

-- CreateTable
CREATE TABLE "google_connections" (
    "id" UUID NOT NULL,
    "user_id" UUID NOT NULL,
    "status" VARCHAR(16) NOT NULL DEFAULT 'connected',
    "account_email" VARCHAR(320),
    "scopes" TEXT[] DEFAULT ARRAY[]::TEXT[],
    "connected_at" TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "last_error_code" VARCHAR(64),
    "updated_at" TIMESTAMPTZ NOT NULL,

    CONSTRAINT "google_connections_pkey" PRIMARY KEY ("id")
);

-- CreateIndex
CREATE INDEX "calendar_sources_user_id_created_at_idx" ON "calendar_sources"("user_id", "created_at");

-- CreateIndex
CREATE INDEX "calendar_snapshots_source_id_created_at_idx" ON "calendar_snapshots"("source_id", "created_at");

-- CreateIndex
CREATE INDEX "calendar_snapshots_user_id_created_at_idx" ON "calendar_snapshots"("user_id", "created_at");

-- CreateIndex
CREATE UNIQUE INDEX "calendar_snapshots_source_id_idempotency_key_key" ON "calendar_snapshots"("source_id", "idempotency_key");

-- CreateIndex
CREATE INDEX "calendar_events_user_id_start_at_idx" ON "calendar_events"("user_id", "start_at");

-- CreateIndex
CREATE INDEX "calendar_events_source_id_push_state_idx" ON "calendar_events"("source_id", "push_state");

-- CreateIndex
CREATE UNIQUE INDEX "calendar_events_source_id_external_id_key" ON "calendar_events"("source_id", "external_id");

-- CreateIndex
CREATE INDEX "calendar_pushes_source_id_started_at_idx" ON "calendar_pushes"("source_id", "started_at");

-- CreateIndex
CREATE INDEX "calendar_pushes_user_id_started_at_idx" ON "calendar_pushes"("user_id", "started_at");

-- CreateIndex
CREATE UNIQUE INDEX "google_connections_user_id_key" ON "google_connections"("user_id");

-- AddForeignKey
ALTER TABLE "calendar_sources" ADD CONSTRAINT "calendar_sources_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE ON UPDATE CASCADE;

-- AddForeignKey
ALTER TABLE "calendar_snapshots" ADD CONSTRAINT "calendar_snapshots_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE ON UPDATE CASCADE;

-- AddForeignKey
ALTER TABLE "calendar_snapshots" ADD CONSTRAINT "calendar_snapshots_source_id_fkey" FOREIGN KEY ("source_id") REFERENCES "calendar_sources"("id") ON DELETE CASCADE ON UPDATE CASCADE;

-- AddForeignKey
ALTER TABLE "calendar_events" ADD CONSTRAINT "calendar_events_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE ON UPDATE CASCADE;

-- AddForeignKey
ALTER TABLE "calendar_events" ADD CONSTRAINT "calendar_events_source_id_fkey" FOREIGN KEY ("source_id") REFERENCES "calendar_sources"("id") ON DELETE CASCADE ON UPDATE CASCADE;

-- AddForeignKey
ALTER TABLE "calendar_pushes" ADD CONSTRAINT "calendar_pushes_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE ON UPDATE CASCADE;

-- AddForeignKey
ALTER TABLE "calendar_pushes" ADD CONSTRAINT "calendar_pushes_source_id_fkey" FOREIGN KEY ("source_id") REFERENCES "calendar_sources"("id") ON DELETE CASCADE ON UPDATE CASCADE;

-- AddForeignKey
ALTER TABLE "google_connections" ADD CONSTRAINT "google_connections_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE ON UPDATE CASCADE;
