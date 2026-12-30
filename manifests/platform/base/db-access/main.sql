-- The shared application database. Each service owns its own tables and is
-- granted the few it reads from another service, listed at the bottom.

-- Fleet's spatial queries need PostGIS, and service logins cannot install it.
-- Fleet's migration refuses to run until this has.
SELECT pg_temp.tm_apply('CREATE EXTENSION IF NOT EXISTS postgis');

SELECT pg_temp.tm_login_role(:'auth_user', :'auth_password');
SELECT pg_temp.tm_login_role(:'fleet_user', :'fleet_password');
SELECT pg_temp.tm_login_role(:'dispatch_user', :'dispatch_password');
SELECT pg_temp.tm_login_role(:'notification_user', :'notification_password');

SELECT pg_temp.tm_apply(format('GRANT CONNECT, TEMPORARY ON DATABASE %I TO %I, %I, %I, %I',
  current_database(), :'auth_user', :'fleet_user', :'dispatch_user', :'notification_user'));
-- Services create their own tables at start-up; a table a service creates is
-- owned by that service and reachable by nobody else.
SELECT pg_temp.tm_apply(format('GRANT USAGE, CREATE ON SCHEMA public TO %I, %I, %I, %I',
  :'auth_user', :'fleet_user', :'dispatch_user', :'notification_user'));

SELECT pg_temp.tm_own(:'auth_user', t) FROM unnest(ARRAY[
  'activity_logs', 'ai_governance_settings', 'ai_request_log', 'auth_events',
  'auth_invites', 'auth_organization_settings', 'auth_password_resets',
  'auth_roles', 'auth_sessions', 'auth_two_factor_enrolments', 'auth_users',
  'auto_block_rules', 'auto_topup_settings', 'blocked_ips',
  'bundle_allocations', 'bundle_carriers', 'bundle_catalog',
  'bundle_transactions', 'communication_rates', 'device_mapping_files',
  'device_setup_requests', 'device_setup_stock_reviews', 'device_stock_waitlist',
  'fleet_sync_retries',
  'installation_checklist_ticks',
  'installation_device_assignments', 'installation_evidence',
  'installation_offer_rejections', 'installation_order_number_seq',
  'installation_orders', 'installer_code_seq', 'installer_notifications',
  'installers', 'invoice_number_sequences', 'iot_sims',
  'm2m_license_plans', 'mikro_migrations_auth',
  'onboarding_application_documents', 'onboarding_applications',
  'onboarding_application_vehicles', 'onboarding_device_requests',
  'onboarding_identity_claims', 'onboarding_indemnity_signatures',
  'onboarding_indemnity_templates', 'onboarding_payments',
  'onboarding_verification_codes', 'onboarding_verification_results',
  'organisation_upgrade_requests', 'plan_entitlements',
  'platform_alert_settings', 'platform_integration_credentials',
  'security_events', 'sim_activation_batches', 'sim_provisioning_requests',
  'spending_limit_settings', 'support_messages', 'support_ticket_attachments',
  'support_ticket_number_seq', 'support_tickets', 'system_device_models', 'system_feature_flags',
  'system_settings', 'system_subscription_plans', 'system_tenant_onboardings',
  'tenant_business_info', 'tenant_device_provisioning_requests',
  'tenant_kyc_documents', 'tenant_mail_credentials', 'tenant_mail_messages', 'tenant_roles',
  'tenant_mail_sync_state', 'tenant_mail_threads', 'tenant_permission_removals',
  'tenant_storage_usage',
  'tenant_terminations', 'tenant_usage_allowance', 'tenant_wallets',
  'tracker_pool_assignments', 'tracker_port_settings',
  'wallet_ledger_entries', 'wallet_top_ups'
]) AS t;

SELECT pg_temp.tm_own(:'fleet_user', c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
  -- fleet_sync_retries is auth's retry queue for syncs to fleet, despite the name.
  AND c.relname <> 'fleet_sync_retries'
  AND (c.relname LIKE 'fleet\_%' OR c.relname IN (
    'mikro_migrations_fleet', 'driver_groups', 'driver_group_drivers',
    'driver_licence_reminders', 'violation_rules', 'violations', 'violation_streaks'
  ));

SELECT pg_temp.tm_own(:'dispatch_user', t) FROM unnest(ARRAY[
  'aggregator_activity', 'aggregator_relationships', 'aggregator_settlements',
  'dispatch_job_attachments', 'dispatch_jobs', 'job_offers', 'operator_ratings',
  'schema_migrations_dispatch'
]) AS t;

SELECT pg_temp.tm_own(:'notification_user', t) FROM unnest(ARRAY[
  'campaign_recipients', 'campaigns', 'campaign_suppressions', 'dead_letters',
  'job_instruction_outcomes', 'notification_delivery_log',
  'notification_preferences', 'platform_canned_replies', 'platform_ivr_prompts',
  'platform_sms_templates', 'platform_voice_calls', 'push_devices',
  'schema_migrations_notification', 'whatsapp_accounts',
  'whatsapp_conversation_messages', 'whatsapp_conversations'
]) AS t;

-- Reads across services. Every one of these is a service reaching into
-- another's data, so each needs a reason; remove a line when its reader
-- moves to an API call.

-- Admin portal device, tenant and dashboard views.
SELECT pg_temp.tm_grant('SELECT', 'fleet_devices', :'auth_user');
SELECT pg_temp.tm_grant('SELECT', 'fleet_drivers', :'auth_user');
SELECT pg_temp.tm_grant('SELECT', 'fleet_vehicles', :'auth_user');
-- Stock import creates unassigned inventory; stock offers and device orders hold, release and assign the units.
SELECT pg_temp.tm_grant(
  'INSERT (id, imei, manufacturer, model, firmware_version, tenant_id, status, lifecycle_status), UPDATE (tenant_id, hold_cause, held_at, hold_reason, assigned_at, updated_at, status, lifecycle_status)',
  'fleet_devices', :'auth_user');
-- Admin portal reviews and advances tenant device setup requests.
SELECT pg_temp.tm_grant('SELECT, UPDATE', 'fleet_device_setup_requests', :'auth_user');
-- Fleet enforces plan quotas when vehicles, drivers and devices are added.
SELECT pg_temp.tm_grant('SELECT', 'plan_entitlements', :'fleet_user');
SELECT pg_temp.tm_grant('SELECT', 'system_subscription_plans', :'fleet_user');
SELECT pg_temp.tm_grant('SELECT', 'system_tenant_onboardings', :'fleet_user');
-- New vehicles in an owner-operator organisation are owned by its owner operator.
SELECT pg_temp.tm_grant('SELECT (id, tenant_id, role_id, created_at)', 'auth_users', :'fleet_user');
-- Filed vehicle papers' expiry dates become compliance documents (fleet migration 20261231172000).
SELECT pg_temp.tm_grant('SELECT (id, application_id, tenant_id, registration_number, document_type, licence_expiry, outcome, created_at)', 'onboarding_vehicle_checks', :'fleet_user');
SELECT pg_temp.tm_grant('SELECT (id, tenant_id)', 'onboarding_applications', :'fleet_user');

-- Tenant requests match a model against inventory, persist the review, and
-- check whether an active stock offer should block a direct status transition.
SELECT pg_temp.tm_grant(
  'SELECT (id, manufacturer, model, device_type, supported_features, onboarding_use_cases, status)',
  'system_device_models', :'fleet_user');
SELECT pg_temp.tm_grant(
  'INSERT (request_id, model_id, reviewed_mix, wait_for_remainder)',
  'device_setup_stock_reviews', :'fleet_user');
SELECT pg_temp.tm_grant('SELECT (id)', 'device_stock_waitlist', :'fleet_user');

SELECT pg_temp.tm_report_unclaimed();
