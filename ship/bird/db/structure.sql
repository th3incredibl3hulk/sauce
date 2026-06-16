SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: citext; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS citext WITH SCHEMA public;


--
-- Name: EXTENSION citext; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION citext IS 'data type for case-insensitive character strings';


--
-- Name: pgcrypto; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;


--
-- Name: EXTENSION pgcrypto; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION pgcrypto IS 'cryptographic functions';


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: account_remember_keys; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.account_remember_keys (
    id bigint NOT NULL,
    deadline timestamp(6) without time zone NOT NULL,
    key character varying NOT NULL
);


--
-- Name: account_remember_keys_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.account_remember_keys_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: account_remember_keys_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.account_remember_keys_id_seq OWNED BY public.account_remember_keys.id;


--
-- Name: account_verification_keys; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.account_verification_keys (
    id bigint NOT NULL,
    email_last_sent timestamp(6) without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    key character varying NOT NULL,
    requested_at timestamp(6) without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);


--
-- Name: account_verification_keys_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.account_verification_keys_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: account_verification_keys_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.account_verification_keys_id_seq OWNED BY public.account_verification_keys.id;


--
-- Name: accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.accounts (
    id bigint NOT NULL,
    email public.citext NOT NULL,
    password_hash character varying,
    role integer DEFAULT 1 NOT NULL,
    status integer DEFAULT 1 NOT NULL,
    tenant_id uuid NOT NULL,
    CONSTRAINT valid_email CHECK ((email OPERATOR(public.~) '^[^,;@ 
]+@[^,@; 
]+.[^,@; 
]+$'::public.citext))
);


--
-- Name: accounts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.accounts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: accounts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.accounts_id_seq OWNED BY public.accounts.id;


--
-- Name: active_storage_attachments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_attachments (
    id bigint NOT NULL,
    blob_id bigint NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    name character varying NOT NULL,
    record_id character varying NOT NULL,
    record_type character varying NOT NULL,
    tenant_id uuid
);

ALTER TABLE ONLY public.active_storage_attachments FORCE ROW LEVEL SECURITY;


--
-- Name: active_storage_attachments_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.active_storage_attachments_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: active_storage_attachments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.active_storage_attachments_id_seq OWNED BY public.active_storage_attachments.id;


--
-- Name: active_storage_blobs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_blobs (
    id bigint NOT NULL,
    byte_size bigint NOT NULL,
    checksum character varying,
    content_type character varying,
    created_at timestamp(6) without time zone NOT NULL,
    filename character varying NOT NULL,
    key character varying NOT NULL,
    metadata text,
    service_name character varying NOT NULL,
    tenant_id uuid
);

ALTER TABLE ONLY public.active_storage_blobs FORCE ROW LEVEL SECURITY;


--
-- Name: active_storage_blobs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.active_storage_blobs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: active_storage_blobs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.active_storage_blobs_id_seq OWNED BY public.active_storage_blobs.id;


--
-- Name: active_storage_postgresql_files; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_postgresql_files (
    id bigint NOT NULL,
    key character varying,
    oid oid,
    tenant_id uuid NOT NULL
);

ALTER TABLE ONLY public.active_storage_postgresql_files FORCE ROW LEVEL SECURITY;


--
-- Name: active_storage_postgresql_files_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.active_storage_postgresql_files_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: active_storage_postgresql_files_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.active_storage_postgresql_files_id_seq OWNED BY public.active_storage_postgresql_files.id;


--
-- Name: active_storage_variant_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_variant_records (
    id bigint NOT NULL,
    blob_id bigint NOT NULL,
    variation_digest character varying NOT NULL,
    tenant_id uuid NOT NULL
);

ALTER TABLE ONLY public.active_storage_variant_records FORCE ROW LEVEL SECURITY;


--
-- Name: active_storage_variant_records_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.active_storage_variant_records_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: active_storage_variant_records_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.active_storage_variant_records_id_seq OWNED BY public.active_storage_variant_records.id;


--
-- Name: ar_internal_metadata; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ar_internal_metadata (
    key character varying NOT NULL,
    value character varying,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: invites; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.invites (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    tenant_id uuid NOT NULL,
    invited_by_id bigint,
    email public.citext NOT NULL,
    token_digest character varying NOT NULL,
    role integer NOT NULL,
    accepted_at timestamp(6) without time zone,
    expires_at timestamp(6) without time zone NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    seed_admin boolean DEFAULT false NOT NULL
);

ALTER TABLE ONLY public.invites FORCE ROW LEVEL SECURITY;


--
-- Name: oauth_applications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.oauth_applications (
    id bigint NOT NULL,
    account_id bigint,
    application_type character varying,
    backchannel_logout_session_required boolean DEFAULT false,
    backchannel_logout_uri character varying,
    client_id character varying NOT NULL,
    client_secret_hash character varying NOT NULL,
    client_uri character varying,
    contacts character varying,
    created_at timestamp(6) without time zone DEFAULT CURRENT_TIMESTAMP(6) NOT NULL,
    description character varying,
    dpop_bound_access_tokens character varying,
    frontchannel_logout_session_required boolean DEFAULT false,
    frontchannel_logout_uri character varying,
    grant_types character varying,
    homepage_url character varying,
    id_token_encrypted_response_alg character varying,
    id_token_encrypted_response_enc character varying,
    id_token_signed_response_alg character varying,
    initiate_login_uri character varying,
    jwks character varying,
    jwks_uri character varying,
    logo_uri character varying,
    name character varying NOT NULL,
    policy_uri character varying,
    post_logout_redirect_uris character varying NOT NULL,
    redirect_uri character varying NOT NULL,
    registration_access_token character varying,
    request_object_encryption_alg character varying,
    request_object_encryption_enc character varying,
    request_object_signing_alg character varying,
    request_uris character varying,
    require_pushed_authorization_requests boolean DEFAULT false CONSTRAINT oauth_applications_require_pushed_authorization_reques_not_null NOT NULL,
    require_signed_request_object boolean,
    response_types character varying,
    scopes character varying NOT NULL,
    sector_identifier_uri character varying,
    software_id character varying,
    software_version character varying,
    subject_type character varying,
    tls_client_auth_san_dns character varying,
    tls_client_auth_san_email character varying,
    tls_client_auth_san_ip character varying,
    tls_client_auth_san_uri character varying,
    tls_client_auth_subject_dn character varying,
    tls_client_certificate_bound_access_tokens boolean DEFAULT false,
    token_endpoint_auth_method character varying,
    tos_uri character varying,
    userinfo_encrypted_response_alg character varying,
    userinfo_encrypted_response_enc character varying,
    userinfo_signed_response_alg character varying
);


--
-- Name: oauth_applications_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.oauth_applications_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: oauth_applications_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.oauth_applications_id_seq OWNED BY public.oauth_applications.id;


--
-- Name: oauth_grants; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.oauth_grants (
    id bigint NOT NULL,
    access_type character varying DEFAULT 'offline'::character varying NOT NULL,
    account_id bigint,
    acr character varying,
    certificate_thumbprint character varying,
    claims character varying,
    claims_locales character varying,
    code character varying,
    code_challenge character varying,
    code_challenge_method character varying,
    created_at timestamp(6) without time zone DEFAULT CURRENT_TIMESTAMP(6) NOT NULL,
    dpop_jkt character varying,
    dpop_jwk character varying,
    expires_in timestamp(6) without time zone NOT NULL,
    last_polled_at timestamp(6) without time zone,
    nonce character varying,
    oauth_application_id bigint,
    redirect_uri character varying,
    refresh_token character varying,
    resource character varying,
    revoked_at timestamp(6) without time zone,
    scopes character varying NOT NULL,
    token character varying,
    type character varying,
    user_code character varying
);


--
-- Name: oauth_grants_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.oauth_grants_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: oauth_grants_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.oauth_grants_id_seq OWNED BY public.oauth_grants.id;


--
-- Name: oauth_pushed_requests; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.oauth_pushed_requests (
    id bigint NOT NULL,
    code character varying NOT NULL,
    dpop_jkt character varying,
    expires_in timestamp(6) without time zone NOT NULL,
    oauth_application_id bigint,
    params character varying NOT NULL
);


--
-- Name: oauth_pushed_requests_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.oauth_pushed_requests_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: oauth_pushed_requests_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.oauth_pushed_requests_id_seq OWNED BY public.oauth_pushed_requests.id;


--
-- Name: oauth_saml_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.oauth_saml_settings (
    id bigint NOT NULL,
    audience character varying,
    check_idp_cert_expiration boolean,
    idp_cert text,
    idp_cert_fingerprint text,
    idp_cert_fingerprint_algorithm character varying,
    issuer character varying NOT NULL,
    name_identifier_format text,
    oauth_application_id bigint
);


--
-- Name: oauth_saml_settings_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.oauth_saml_settings_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: oauth_saml_settings_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.oauth_saml_settings_id_seq OWNED BY public.oauth_saml_settings.id;


--
-- Name: schema_migrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.schema_migrations (
    version character varying NOT NULL
);


--
-- Name: source_documents; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.source_documents (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    byte_size bigint,
    client_batch_id uuid,
    content_hash text,
    created_at timestamp(6) without time zone NOT NULL,
    deleted_at timestamp with time zone,
    filename text NOT NULL,
    mime_type text NOT NULL,
    project_id uuid NOT NULL,
    relative_path text NOT NULL,
    skip_reason text,
    status text DEFAULT 'pending'::text NOT NULL,
    tenant_id uuid,
    updated_at timestamp(6) without time zone NOT NULL,
    upload_batch_id uuid,
    yaml_frontmatter jsonb,
    "overlay" text,
    CONSTRAINT source_documents_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'extracting'::text, 'completed'::text, 'failed'::text, 'skipped'::text])))
);

ALTER TABLE ONLY public.source_documents FORCE ROW LEVEL SECURITY;


--
-- Name: source_extractions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.source_extractions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    deleted_at timestamp with time zone,
    error_payload jsonb,
    extractor_version text NOT NULL,
    finished_at timestamp with time zone,
    note_count integer DEFAULT 0 NOT NULL,
    source_document_id uuid NOT NULL,
    started_at timestamp with time zone,
    status text DEFAULT 'pending'::text NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    tenant_id uuid NOT NULL
);

ALTER TABLE ONLY public.source_extractions FORCE ROW LEVEL SECURITY;


--
-- Name: tenants; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tenants (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    name text NOT NULL,
    slug public.citext NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: account_remember_keys id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_remember_keys ALTER COLUMN id SET DEFAULT nextval('public.account_remember_keys_id_seq'::regclass);


--
-- Name: account_verification_keys id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_verification_keys ALTER COLUMN id SET DEFAULT nextval('public.account_verification_keys_id_seq'::regclass);


--
-- Name: accounts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts ALTER COLUMN id SET DEFAULT nextval('public.accounts_id_seq'::regclass);


--
-- Name: active_storage_attachments id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_attachments ALTER COLUMN id SET DEFAULT nextval('public.active_storage_attachments_id_seq'::regclass);


--
-- Name: active_storage_blobs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_blobs ALTER COLUMN id SET DEFAULT nextval('public.active_storage_blobs_id_seq'::regclass);


--
-- Name: active_storage_postgresql_files id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_postgresql_files ALTER COLUMN id SET DEFAULT nextval('public.active_storage_postgresql_files_id_seq'::regclass);


--
-- Name: active_storage_variant_records id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records ALTER COLUMN id SET DEFAULT nextval('public.active_storage_variant_records_id_seq'::regclass);


--
-- Name: oauth_applications id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_applications ALTER COLUMN id SET DEFAULT nextval('public.oauth_applications_id_seq'::regclass);


--
-- Name: oauth_grants id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_grants ALTER COLUMN id SET DEFAULT nextval('public.oauth_grants_id_seq'::regclass);


--
-- Name: oauth_pushed_requests id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_pushed_requests ALTER COLUMN id SET DEFAULT nextval('public.oauth_pushed_requests_id_seq'::regclass);


--
-- Name: oauth_saml_settings id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_saml_settings ALTER COLUMN id SET DEFAULT nextval('public.oauth_saml_settings_id_seq'::regclass);


--
-- Name: account_remember_keys account_remember_keys_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_remember_keys
    ADD CONSTRAINT account_remember_keys_pkey PRIMARY KEY (id);


--
-- Name: account_verification_keys account_verification_keys_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_verification_keys
    ADD CONSTRAINT account_verification_keys_pkey PRIMARY KEY (id);


--
-- Name: accounts accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_pkey PRIMARY KEY (id);


--
-- Name: active_storage_attachments active_storage_attachments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_attachments
    ADD CONSTRAINT active_storage_attachments_pkey PRIMARY KEY (id);


--
-- Name: active_storage_blobs active_storage_blobs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_blobs
    ADD CONSTRAINT active_storage_blobs_pkey PRIMARY KEY (id);


--
-- Name: active_storage_postgresql_files active_storage_postgresql_files_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_postgresql_files
    ADD CONSTRAINT active_storage_postgresql_files_pkey PRIMARY KEY (id);


--
-- Name: active_storage_variant_records active_storage_variant_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records
    ADD CONSTRAINT active_storage_variant_records_pkey PRIMARY KEY (id);


--
-- Name: ar_internal_metadata ar_internal_metadata_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ar_internal_metadata
    ADD CONSTRAINT ar_internal_metadata_pkey PRIMARY KEY (key);


--
-- Name: invites invites_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invites
    ADD CONSTRAINT invites_pkey PRIMARY KEY (id);


--
-- Name: oauth_applications oauth_applications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_applications
    ADD CONSTRAINT oauth_applications_pkey PRIMARY KEY (id);


--
-- Name: oauth_grants oauth_grants_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_grants
    ADD CONSTRAINT oauth_grants_pkey PRIMARY KEY (id);


--
-- Name: oauth_pushed_requests oauth_pushed_requests_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_pushed_requests
    ADD CONSTRAINT oauth_pushed_requests_pkey PRIMARY KEY (id);


--
-- Name: oauth_saml_settings oauth_saml_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_saml_settings
    ADD CONSTRAINT oauth_saml_settings_pkey PRIMARY KEY (id);


--
-- Name: schema_migrations schema_migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schema_migrations
    ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (version);


--
-- Name: source_documents source_documents_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.source_documents
    ADD CONSTRAINT source_documents_pkey PRIMARY KEY (id);


--
-- Name: source_extractions source_extractions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.source_extractions
    ADD CONSTRAINT source_extractions_pkey PRIMARY KEY (id);


--
-- Name: tenants tenants_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tenants
    ADD CONSTRAINT tenants_pkey PRIMARY KEY (id);


--
-- Name: idx_source_extractions_live_by_document; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_source_extractions_live_by_document ON public.source_extractions USING btree (source_document_id) WHERE (deleted_at IS NULL);


--
-- Name: index_accounts_on_email; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_accounts_on_email ON public.accounts USING btree (email) WHERE (status = ANY (ARRAY[1, 2]));


--
-- Name: index_accounts_on_tenant_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounts_on_tenant_id ON public.accounts USING btree (tenant_id);


--
-- Name: index_active_storage_attachments_on_blob_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_active_storage_attachments_on_blob_id ON public.active_storage_attachments USING btree (blob_id);


--
-- Name: index_active_storage_attachments_on_tenant_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_active_storage_attachments_on_tenant_id ON public.active_storage_attachments USING btree (tenant_id);


--
-- Name: index_active_storage_attachments_uniqueness; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_attachments_uniqueness ON public.active_storage_attachments USING btree (record_type, record_id, name, blob_id);


--
-- Name: index_active_storage_blobs_on_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_blobs_on_key ON public.active_storage_blobs USING btree (key);


--
-- Name: index_active_storage_blobs_on_tenant_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_active_storage_blobs_on_tenant_id ON public.active_storage_blobs USING btree (tenant_id);


--
-- Name: index_active_storage_postgresql_files_on_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_postgresql_files_on_key ON public.active_storage_postgresql_files USING btree (key);


--
-- Name: index_active_storage_postgresql_files_on_tenant_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_active_storage_postgresql_files_on_tenant_id ON public.active_storage_postgresql_files USING btree (tenant_id);


--
-- Name: index_active_storage_variant_records_on_tenant_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_active_storage_variant_records_on_tenant_id ON public.active_storage_variant_records USING btree (tenant_id);


--
-- Name: index_active_storage_variant_records_uniqueness; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_variant_records_uniqueness ON public.active_storage_variant_records USING btree (blob_id, variation_digest);


--
-- Name: index_invites_on_expires_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_invites_on_expires_at ON public.invites USING btree (expires_at);


--
-- Name: index_invites_on_invited_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_invites_on_invited_by_id ON public.invites USING btree (invited_by_id);


--
-- Name: index_invites_on_tenant_id_and_accepted_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_invites_on_tenant_id_and_accepted_at ON public.invites USING btree (tenant_id, accepted_at);


--
-- Name: index_invites_on_token_digest; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_invites_on_token_digest ON public.invites USING btree (token_digest);


--
-- Name: index_invites_one_pending_per_email_per_tenant; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_invites_one_pending_per_email_per_tenant ON public.invites USING btree (tenant_id, email) WHERE (accepted_at IS NULL);


--
-- Name: index_invites_one_pending_seed_admin_per_tenant; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_invites_one_pending_seed_admin_per_tenant ON public.invites USING btree (tenant_id, seed_admin) WHERE ((seed_admin = true) AND (accepted_at IS NULL));


--
-- Name: index_invites_pending; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_invites_pending ON public.invites USING btree (tenant_id, expires_at) WHERE (accepted_at IS NULL);


--
-- Name: index_oauth_applications_on_client_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_oauth_applications_on_client_id ON public.oauth_applications USING btree (client_id);


--
-- Name: index_oauth_grants_on_oauth_application_id_and_code; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_oauth_grants_on_oauth_application_id_and_code ON public.oauth_grants USING btree (oauth_application_id, code);


--
-- Name: index_oauth_grants_on_refresh_token; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_oauth_grants_on_refresh_token ON public.oauth_grants USING btree (refresh_token);


--
-- Name: index_oauth_grants_on_token; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_oauth_grants_on_token ON public.oauth_grants USING btree (token);


--
-- Name: index_oauth_grants_on_user_code; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_oauth_grants_on_user_code ON public.oauth_grants USING btree (user_code);


--
-- Name: index_oauth_pushed_requests_on_code; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_oauth_pushed_requests_on_code ON public.oauth_pushed_requests USING btree (code);


--
-- Name: index_oauth_pushed_requests_on_oauth_application_id_and_code; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_oauth_pushed_requests_on_oauth_application_id_and_code ON public.oauth_pushed_requests USING btree (oauth_application_id, code);


--
-- Name: index_oauth_saml_settings_on_issuer; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_oauth_saml_settings_on_issuer ON public.oauth_saml_settings USING btree (issuer);


--
-- Name: index_source_documents_on_project_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_source_documents_on_project_id ON public.source_documents USING btree (project_id);


--
-- Name: index_source_documents_on_project_id_and_client_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_source_documents_on_project_id_and_client_batch_id ON public.source_documents USING btree (project_id, client_batch_id) WHERE (client_batch_id IS NOT NULL);


--
-- Name: index_source_documents_on_project_id_and_content_hash_live; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_source_documents_on_project_id_and_content_hash_live ON public.source_documents USING btree (tenant_id, project_id, content_hash) WHERE ((deleted_at IS NULL) AND (content_hash IS NOT NULL));


--
-- Name: index_source_documents_on_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_source_documents_on_status ON public.source_documents USING btree (status);


--
-- Name: index_source_documents_on_tenant_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_source_documents_on_tenant_id ON public.source_documents USING btree (tenant_id);


--
-- Name: index_source_documents_on_upload_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_source_documents_on_upload_batch_id ON public.source_documents USING btree (upload_batch_id);


--
-- Name: index_source_extractions_on_tenant_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_source_extractions_on_tenant_id ON public.source_extractions USING btree (tenant_id);


--
-- Name: index_tenants_on_slug; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_tenants_on_slug ON public.tenants USING btree (slug);


--
-- Name: source_extractions fk_rails_1ae39ebe0b; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.source_extractions
    ADD CONSTRAINT fk_rails_1ae39ebe0b FOREIGN KEY (source_document_id) REFERENCES public.source_documents(id) ON DELETE CASCADE;


--
-- Name: oauth_applications fk_rails_211c1cecac; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_applications
    ADD CONSTRAINT fk_rails_211c1cecac FOREIGN KEY (account_id) REFERENCES public.accounts(id);


--
-- Name: account_verification_keys fk_rails_2e3b612008; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_verification_keys
    ADD CONSTRAINT fk_rails_2e3b612008 FOREIGN KEY (id) REFERENCES public.accounts(id);


--
-- Name: oauth_grants fk_rails_3e095b0b7e; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_grants
    ADD CONSTRAINT fk_rails_3e095b0b7e FOREIGN KEY (account_id) REFERENCES public.accounts(id);


--
-- Name: invites fk_rails_3f0a52c661; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invites
    ADD CONSTRAINT fk_rails_3f0a52c661 FOREIGN KEY (invited_by_id) REFERENCES public.accounts(id) ON DELETE SET NULL;


--
-- Name: active_storage_variant_records fk_rails_44b5c7c4a1; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records
    ADD CONSTRAINT fk_rails_44b5c7c4a1 FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE RESTRICT;


--
-- Name: oauth_saml_settings fk_rails_73255239bb; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_saml_settings
    ADD CONSTRAINT fk_rails_73255239bb FOREIGN KEY (oauth_application_id) REFERENCES public.oauth_applications(id);


--
-- Name: active_storage_postgresql_files fk_rails_874a13d04b; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_postgresql_files
    ADD CONSTRAINT fk_rails_874a13d04b FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE RESTRICT;


--
-- Name: active_storage_variant_records fk_rails_993965df05; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records
    ADD CONSTRAINT fk_rails_993965df05 FOREIGN KEY (blob_id) REFERENCES public.active_storage_blobs(id);


--
-- Name: account_remember_keys fk_rails_9b2f6d8501; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_remember_keys
    ADD CONSTRAINT fk_rails_9b2f6d8501 FOREIGN KEY (id) REFERENCES public.accounts(id);


--
-- Name: invites fk_rails_aa8931b25d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invites
    ADD CONSTRAINT fk_rails_aa8931b25d FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;


--
-- Name: active_storage_attachments fk_rails_c3b3935057; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_attachments
    ADD CONSTRAINT fk_rails_c3b3935057 FOREIGN KEY (blob_id) REFERENCES public.active_storage_blobs(id);


--
-- Name: oauth_pushed_requests fk_rails_c46eab5056; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_pushed_requests
    ADD CONSTRAINT fk_rails_c46eab5056 FOREIGN KEY (oauth_application_id) REFERENCES public.oauth_applications(id);


--
-- Name: oauth_grants fk_rails_d5addd7cc9; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_grants
    ADD CONSTRAINT fk_rails_d5addd7cc9 FOREIGN KEY (oauth_application_id) REFERENCES public.oauth_applications(id);


--
-- Name: accounts fk_rails_ec5cb9c3f9; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT fk_rails_ec5cb9c3f9 FOREIGN KEY (tenant_id) REFERENCES public.tenants(id);


--
-- Name: active_storage_attachments; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.active_storage_attachments ENABLE ROW LEVEL SECURITY;

--
-- Name: active_storage_blobs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.active_storage_blobs ENABLE ROW LEVEL SECURITY;

--
-- Name: active_storage_postgresql_files; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.active_storage_postgresql_files ENABLE ROW LEVEL SECURITY;

--
-- Name: active_storage_variant_records; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.active_storage_variant_records ENABLE ROW LEVEL SECURITY;

--
-- Name: invites; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.invites ENABLE ROW LEVEL SECURITY;

--
-- Name: source_documents; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.source_documents ENABLE ROW LEVEL SECURITY;

--
-- Name: source_extractions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.source_extractions ENABLE ROW LEVEL SECURITY;

--
-- Name: active_storage_attachments tenant_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tenant_isolation ON public.active_storage_attachments USING ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::uuid)) WITH CHECK ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::uuid));


--
-- Name: active_storage_blobs tenant_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tenant_isolation ON public.active_storage_blobs USING ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::uuid)) WITH CHECK ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::uuid));


--
-- Name: active_storage_postgresql_files tenant_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tenant_isolation ON public.active_storage_postgresql_files USING ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::uuid)) WITH CHECK ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::uuid));


--
-- Name: active_storage_variant_records tenant_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tenant_isolation ON public.active_storage_variant_records USING ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::uuid)) WITH CHECK ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::uuid));


--
-- Name: invites tenant_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tenant_isolation ON public.invites USING ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::uuid)) WITH CHECK ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::uuid));


--
-- Name: source_documents tenant_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tenant_isolation ON public.source_documents USING ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::uuid)) WITH CHECK ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::uuid));


--
-- Name: source_extractions tenant_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tenant_isolation ON public.source_extractions USING ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::uuid)) WITH CHECK ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::uuid));


--
-- PostgreSQL database dump complete
--

SET search_path TO "$user", public;

INSERT INTO "schema_migrations" (version) VALUES
('20260517000001'),
('20260514000001'),
('20260513000001'),
('20260510000003'),
('20260510000002'),
('20260510000001'),
('20260509000003'),
('20260509000002'),
('20260509000001'),
('20260507000004'),
('20260507000002'),
('20260507000001'),
('20260502000003'),
('20260502000002'),
('20260502000001'),
('20260501033726'),
('20260429000001'),
('20260428032358'),
('20260427235917'),
('20260427000004'),
('20260427000003'),
('20260427000002'),
('20260427000001'),
('20260426201554'),
('20260425041200'),
('20260425041100');

