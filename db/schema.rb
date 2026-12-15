# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_15_180000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "active_storage_attachments", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.bigint "record_id", null: false
    t.string "record_type", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.string "content_type"
    t.datetime "created_at", null: false
    t.string "filename", null: false
    t.string "key", null: false
    t.text "metadata"
    t.string "service_name", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "assistant_conversations", force: :cascade do |t|
    t.string "claude_session_id"
    t.datetime "created_at", null: false
    t.bigint "editorial_plan_id"
    t.bigint "organization_id", null: false
    t.bigint "post_id"
    t.string "token", null: false
    t.datetime "updated_at", null: false
    t.index ["editorial_plan_id"], name: "index_assistant_conversations_on_editorial_plan_id", unique: true
    t.index ["organization_id"], name: "index_assistant_conversations_on_organization_id"
    t.index ["post_id"], name: "index_assistant_conversations_on_post_id", unique: true
    t.index ["token"], name: "index_assistant_conversations_on_token", unique: true
  end

  create_table "assistant_messages", force: :cascade do |t|
    t.bigint "assistant_conversation_id", null: false
    t.jsonb "attachments", default: [], null: false
    t.text "content", default: "", null: false
    t.datetime "created_at", null: false
    t.string "role", null: false
    t.datetime "updated_at", null: false
    t.index ["assistant_conversation_id"], name: "index_assistant_messages_on_assistant_conversation_id"
    t.check_constraint "role::text = ANY (ARRAY['user'::character varying::text, 'assistant'::character varying::text])", name: "assistant_messages_role_valid"
  end

  create_table "editorial_plan_goals", force: :cascade do |t|
    t.decimal "baseline", precision: 12, scale: 2
    t.datetime "created_at", null: false
    t.bigint "editorial_plan_id", null: false
    t.decimal "final", precision: 12, scale: 2
    t.string "metric", null: false
    t.text "rationale"
    t.bigint "social_page_id", null: false
    t.decimal "target", precision: 12, scale: 2, null: false
    t.datetime "updated_at", null: false
    t.index ["editorial_plan_id", "social_page_id", "metric"], name: "index_editorial_plan_goals_unique", unique: true
    t.index ["editorial_plan_id"], name: "index_editorial_plan_goals_on_editorial_plan_id"
    t.index ["social_page_id"], name: "index_editorial_plan_goals_on_social_page_id"
    t.check_constraint "metric::text = ANY (ARRAY['followers'::character varying::text, 'page_visits'::character varying::text, 'page_views'::character varying::text, 'page_reach'::character varying::text, 'page_engagements'::character varying::text, 'content_views'::character varying::text, 'content_reach'::character varying::text, 'content_reactions'::character varying::text, 'content_shares'::character varying::text])", name: "editorial_plan_goals_metric_valid"
  end

  create_table "editorial_plan_reviews", force: :cascade do |t|
    t.bigint "assistant_message_id"
    t.date "covered_from", null: false
    t.date "covered_to", null: false
    t.datetime "created_at", null: false
    t.bigint "editorial_plan_id", null: false
    t.text "error"
    t.string "status", default: "running", null: false
    t.string "trigger", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index ["editorial_plan_id"], name: "index_editorial_plan_reviews_on_editorial_plan_id"
    t.index ["user_id"], name: "index_editorial_plan_reviews_on_user_id"
    t.check_constraint "covered_to >= covered_from", name: "editorial_plan_reviews_dates_in_order"
    t.check_constraint "status::text = ANY (ARRAY['running'::character varying, 'done'::character varying, 'failed'::character varying]::text[])", name: "editorial_plan_reviews_status_valid"
    t.check_constraint "trigger::text = ANY (ARRAY['auto'::character varying, 'manual'::character varying, 'final'::character varying]::text[])", name: "editorial_plan_reviews_trigger_valid"
  end

  create_table "editorial_plan_slots", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "editorial_plan_id", null: false
    t.string "format", null: false
    t.text "idea", null: false
    t.string "platforms", default: [], null: false, array: true
    t.bigint "post_id"
    t.datetime "publish_at", null: false
    t.string "rubric"
    t.datetime "updated_at", null: false
    t.index ["editorial_plan_id", "publish_at"], name: "index_editorial_plan_slots_on_editorial_plan_id_and_publish_at"
    t.index ["editorial_plan_id"], name: "index_editorial_plan_slots_on_editorial_plan_id"
    t.index ["post_id"], name: "index_editorial_plan_slots_on_post_id", unique: true
    t.check_constraint "cardinality(platforms) > 0", name: "editorial_plan_slots_with_platforms"
    t.check_constraint "format::text = ANY (ARRAY['foto'::character varying, 'album'::character varying, 'video'::character varying, 'testo'::character varying, 'storia'::character varying]::text[])", name: "editorial_plan_slots_format_valid"
  end

  create_table "editorial_plans", force: :cascade do |t|
    t.datetime "approved_at"
    t.datetime "closed_at"
    t.datetime "created_at", null: false
    t.text "deviations"
    t.text "document"
    t.date "ends_on"
    t.text "final_report"
    t.datetime "final_report_at"
    t.bigint "organization_id", null: false
    t.jsonb "pending_changes"
    t.datetime "pending_changes_at"
    t.integer "stage", default: 1, null: false
    t.date "starts_on"
    t.string "status", default: "preparing", null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index ["organization_id"], name: "index_editorial_plans_on_organization_id"
    t.index ["organization_id"], name: "index_editorial_plans_one_open_per_organization", unique: true, where: "((status)::text = ANY (ARRAY[('preparing'::character varying)::text, ('active'::character varying)::text]))"
    t.index ["user_id"], name: "index_editorial_plans_on_user_id"
    t.check_constraint "(status::text = ANY (ARRAY['preparing'::character varying::text, 'cancelled'::character varying::text])) OR starts_on IS NOT NULL AND ends_on IS NOT NULL", name: "editorial_plans_dates_when_started"
    t.check_constraint "ends_on IS NULL OR starts_on IS NULL OR ends_on >= starts_on", name: "editorial_plans_dates_in_order"
    t.check_constraint "stage >= 1 AND stage <= 6", name: "editorial_plans_stage_valid"
    t.check_constraint "status::text = ANY (ARRAY['preparing'::character varying::text, 'active'::character varying::text, 'completed'::character varying::text, 'cancelled'::character varying::text])", name: "editorial_plans_status_valid"
  end

  create_table "memberships", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "organization_id", null: false
    t.string "role", default: "guest", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["organization_id", "user_id"], name: "index_memberships_on_organization_id_and_user_id", unique: true
    t.index ["organization_id"], name: "index_memberships_on_organization_id"
    t.index ["user_id"], name: "index_memberships_on_user_id"
    t.check_constraint "role::text = ANY (ARRAY['guest'::character varying::text, 'editor'::character varying::text])", name: "memberships_role_check"
  end

  create_table "music_tracks", force: :cascade do |t|
    t.string "author"
    t.datetime "created_at", null: false
    t.float "duration"
    t.boolean "enabled", default: true, null: false
    t.string "instruments"
    t.string "license", null: false
    t.string "moods", default: [], null: false, array: true
    t.text "notes"
    t.bigint "organization_id", null: false
    t.string "source_tags"
    t.string "source_url", null: false
    t.string "suitable_for"
    t.string "tempo", null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.boolean "vocals", default: false, null: false
    t.index ["organization_id"], name: "index_music_tracks_on_organization_id"
    t.index ["title"], name: "index_music_tracks_on_title"
  end

  create_table "organizations", force: :cascade do |t|
    t.text "assistant_instructions"
    t.text "communication_profile"
    t.string "context_urls", default: [], null: false, array: true
    t.datetime "created_at", null: false
    t.boolean "deleted", default: false, null: false
    t.string "description"
    t.string "email"
    t.string "name", null: false
    t.string "payoff"
    t.string "phone"
    t.datetime "profile_analyzed_at"
    t.text "report_preface"
    t.date "social_sync_since"
    t.datetime "updated_at", null: false
    t.index "lower((name)::text)", name: "index_organizations_on_lower_name", unique: true
  end

  create_table "posts", force: :cascade do |t|
    t.text "body", default: "", null: false
    t.datetime "created_at", null: false
    t.string "kind", default: "post", null: false
    t.bigint "media_order", default: [], null: false, array: true
    t.text "notes"
    t.bigint "organization_id", null: false
    t.string "origin", default: "tinytales", null: false
    t.datetime "publish_at"
    t.datetime "removed_from_social_at"
    t.string "status", default: "draft", null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index ["kind"], name: "index_posts_on_kind"
    t.index ["organization_id"], name: "index_posts_on_organization_id"
    t.index ["publish_at"], name: "index_posts_on_publish_at"
    t.index ["status"], name: "index_posts_on_status"
    t.index ["user_id"], name: "index_posts_on_user_id"
    t.check_constraint "kind::text <> 'story'::text OR body = ''::text", name: "posts_story_without_body"
    t.check_constraint "kind::text = ANY (ARRAY['post'::character varying::text, 'story'::character varying::text])", name: "posts_kind_valid"
    t.check_constraint "origin::text = ANY (ARRAY['tinytales'::character varying::text, 'facebook'::character varying::text, 'instagram'::character varying::text])", name: "posts_origin_valid"
    t.check_constraint "status::text = ANY (ARRAY['draft'::character varying::text, 'scheduled'::character varying::text, 'published'::character varying::text])", name: "posts_status_valid"
    t.check_constraint "user_id IS NOT NULL OR origin::text <> 'tinytales'::text", name: "posts_user_unless_imported"
  end

  create_table "publication_metrics", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "measured_at", null: false
    t.date "measured_on", null: false
    t.bigint "publication_id", null: false
    t.jsonb "reactions_by_type", default: {}, null: false
    t.string "remote_id", null: false
    t.integer "total_reach", null: false
    t.integer "total_reactions"
    t.integer "total_shares"
    t.integer "total_views", null: false
    t.datetime "updated_at", null: false
    t.index ["publication_id", "measured_on"], name: "index_publication_metrics_on_publication_id_and_measured_on", unique: true
  end

  create_table "publications", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "missed_at"
    t.bigint "post_id", null: false
    t.string "remote_id"
    t.string "remote_kind"
    t.string "remote_media_ids", default: [], null: false, array: true
    t.string "remote_permalink"
    t.string "remote_post_id"
    t.bigint "social_page_id", null: false
    t.text "sync_error"
    t.datetime "synced_at"
    t.bigint "synced_media_order", default: [], null: false, array: true
    t.datetime "updated_at", null: false
    t.index ["post_id", "social_page_id"], name: "index_publications_on_post_id_and_social_page_id", unique: true
    t.index ["post_id"], name: "index_publications_on_post_id"
    t.index ["remote_id"], name: "index_publications_on_remote_id"
    t.index ["social_page_id"], name: "index_publications_on_social_page_id"
  end

  create_table "social_page_metrics", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "engagements"
    t.integer "followers"
    t.date "measured_on", null: false
    t.integer "page_visits"
    t.integer "reach"
    t.integer "reach_week"
    t.bigint "social_page_id", null: false
    t.datetime "updated_at", null: false
    t.integer "views"
    t.index ["social_page_id", "measured_on"], name: "index_social_page_metrics_on_social_page_id_and_measured_on", unique: true
    t.index ["social_page_id"], name: "index_social_page_metrics_on_social_page_id"
  end

  create_table "social_pages", force: :cascade do |t|
    t.text "access_token"
    t.datetime "created_at", null: false
    t.string "external_id"
    t.datetime "metrics_paused_until"
    t.string "name", null: false
    t.bigint "organization_id", null: false
    t.datetime "page_metrics_read_at"
    t.string "platform", null: false
    t.datetime "posts_synced_at"
    t.datetime "updated_at", null: false
    t.string "url", null: false
    t.index ["organization_id", "platform"], name: "index_social_pages_on_organization_id_and_platform", unique: true
    t.index ["organization_id"], name: "index_social_pages_on_organization_id"
    t.index ["url"], name: "index_social_pages_on_url", unique: true
  end

  create_table "users", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.string "first_name", null: false
    t.string "last_name", null: false
    t.datetime "remember_created_at"
    t.string "role"
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_users_on_email", unique: true
    t.check_constraint "role IS NULL OR role::text = 'admin'::text", name: "users_role_check"
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "assistant_conversations", "editorial_plans", on_delete: :cascade
  add_foreign_key "assistant_conversations", "organizations"
  add_foreign_key "assistant_conversations", "posts", on_delete: :cascade
  add_foreign_key "assistant_messages", "assistant_conversations", on_delete: :cascade
  add_foreign_key "editorial_plan_goals", "editorial_plans", on_delete: :cascade
  add_foreign_key "editorial_plan_goals", "social_pages"
  add_foreign_key "editorial_plan_reviews", "assistant_messages", on_delete: :nullify
  add_foreign_key "editorial_plan_reviews", "editorial_plans", on_delete: :cascade
  add_foreign_key "editorial_plan_reviews", "users", on_delete: :nullify
  add_foreign_key "editorial_plan_slots", "editorial_plans", on_delete: :cascade
  add_foreign_key "editorial_plan_slots", "posts", on_delete: :nullify
  add_foreign_key "editorial_plans", "organizations"
  add_foreign_key "editorial_plans", "users", on_delete: :nullify
  add_foreign_key "memberships", "organizations"
  add_foreign_key "memberships", "users", on_delete: :cascade
  add_foreign_key "music_tracks", "organizations"
  add_foreign_key "posts", "organizations"
  add_foreign_key "posts", "users"
  add_foreign_key "publication_metrics", "publications", on_delete: :cascade
  add_foreign_key "publications", "posts", on_delete: :cascade
  add_foreign_key "publications", "social_pages"
  add_foreign_key "social_page_metrics", "social_pages"
  add_foreign_key "social_pages", "organizations"
end
