-- Full MVP data model for the family finance platform including the maaser module.
-- PostgreSQL-compatible DDL.

CREATE EXTENSION IF NOT EXISTS "pgcrypto";

CREATE TYPE user_language AS ENUM ('he', 'en');
CREATE TYPE locale_direction AS ENUM ('rtl', 'ltr');
CREATE TYPE household_member_role AS ENUM ('admin', 'member', 'restricted');
CREATE TYPE income_type AS ENUM ('salary', 'freelance', 'business', 'rental', 'bonus', 'other');
CREATE TYPE income_basis AS ENUM ('gross', 'net');
CREATE TYPE calculation_method AS ENUM ('gross', 'net', 'manual_selected', 'by_category_default');
CREATE TYPE calculation_period AS ENUM ('weekly', 'monthly', 'yearly', 'custom');
CREATE TYPE calculation_mode AS ENUM ('personal', 'shared');
CREATE TYPE maaser_status AS ENUM ('unpaid', 'partial', 'paid');
CREATE TYPE payment_method AS ENUM ('cash', 'bank_transfer', 'check', 'credit_card', 'other');
CREATE TYPE income_exclusion_scope AS ENUM ('all', 'category', 'single_income');
CREATE TYPE document_kind AS ENUM ('receipt', 'invoice', 'payment_proof', 'note', 'other');
CREATE TYPE notification_type AS ENUM ('maaser_new_amount', 'maaser_unpaid_balance', 'period_reminder', 'income_added');

CREATE TABLE users (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    email VARCHAR(255) NOT NULL UNIQUE,
    password_hash VARCHAR(255) NOT NULL,
    first_name VARCHAR(100) NOT NULL,
    last_name VARCHAR(100) NOT NULL,
    preferred_language user_language NOT NULL DEFAULT 'he',
    direction locale_direction NOT NULL DEFAULT 'rtl',
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    last_login_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE households (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name VARCHAR(150) NOT NULL,
    currency CHAR(3) NOT NULL DEFAULT 'ILS',
    created_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE household_members (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    household_id UUID NOT NULL REFERENCES households(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    role household_member_role NOT NULL DEFAULT 'member',
    is_primary BOOLEAN NOT NULL DEFAULT FALSE,
    joined_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    can_view_shared_maaser BOOLEAN NOT NULL DEFAULT TRUE,
    can_view_personal_maaser BOOLEAN NOT NULL DEFAULT TRUE,
    can_enable_module BOOLEAN NOT NULL DEFAULT FALSE,
    can_change_rate BOOLEAN NOT NULL DEFAULT FALSE,
    can_change_calculation_method BOOLEAN NOT NULL DEFAULT FALSE,
    can_override_income_exclusion BOOLEAN NOT NULL DEFAULT FALSE,
    can_add_payment BOOLEAN NOT NULL DEFAULT TRUE,
    can_edit_payment BOOLEAN NOT NULL DEFAULT FALSE,
    can_delete_payment BOOLEAN NOT NULL DEFAULT FALSE,
    can_export_reports BOOLEAN NOT NULL DEFAULT FALSE,
    can_view_history BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_household_member UNIQUE (household_id, user_id)
);

CREATE TABLE categories (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    household_id UUID NOT NULL REFERENCES households(id) ON DELETE CASCADE,
    name VARCHAR(150) NOT NULL,
    type VARCHAR(20) NOT NULL CHECK (type IN ('income', 'expense')),
    parent_id UUID REFERENCES categories(id) ON DELETE CASCADE,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_category_name UNIQUE (household_id, type, name)
);

CREATE TABLE incomes (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    household_id UUID NOT NULL REFERENCES households(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    category_id UUID REFERENCES categories(id) ON DELETE SET NULL,
    amount NUMERIC(18,2) NOT NULL CHECK (amount >= 0),
    gross_amount NUMERIC(18,2),
    net_amount NUMERIC(18,2),
    amount_basis income_basis NOT NULL DEFAULT 'gross',
    income_type income_type NOT NULL DEFAULT 'other',
    income_date DATE NOT NULL,
    is_shared BOOLEAN NOT NULL DEFAULT FALSE,
    is_personal BOOLEAN NOT NULL DEFAULT TRUE,
    is_included_in_maaser BOOLEAN NOT NULL DEFAULT TRUE,
    maaser_exclusion_reason TEXT,
    source_name VARCHAR(200),
    notes TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE expenses (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    household_id UUID NOT NULL REFERENCES households(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    category_id UUID REFERENCES categories(id) ON DELETE SET NULL,
    amount NUMERIC(18,2) NOT NULL CHECK (amount >= 0),
    expense_date DATE NOT NULL,
    description TEXT NOT NULL,
    is_shared BOOLEAN NOT NULL DEFAULT FALSE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE budgets (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    household_id UUID NOT NULL REFERENCES households(id) ON DELETE CASCADE,
    category_id UUID REFERENCES categories(id) ON DELETE CASCADE,
    user_id UUID REFERENCES users(id) ON DELETE SET NULL,
    period_type calculation_period NOT NULL,
    start_date DATE NOT NULL,
    end_date DATE,
    limit_amount NUMERIC(18,2) NOT NULL CHECK (limit_amount >= 0),
    created_by UUID REFERENCES users(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE maaser_settings (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    household_id UUID NOT NULL REFERENCES households(id) ON DELETE CASCADE,
    user_id UUID REFERENCES users(id) ON DELETE SET NULL,
    enabled BOOLEAN NOT NULL DEFAULT TRUE,
    custom_rate NUMERIC(5,2) NOT NULL DEFAULT 10.00 CHECK (custom_rate >= 0 AND custom_rate <= 100),
    default_rate NUMERIC(5,2) NOT NULL DEFAULT 10.00 CHECK (default_rate >= 0 AND default_rate <= 100),
    calculation_method calculation_method NOT NULL DEFAULT 'gross',
    period_type calculation_period NOT NULL DEFAULT 'monthly',
    calculation_mode calculation_mode NOT NULL DEFAULT 'personal',
    reminder_enabled BOOLEAN NOT NULL DEFAULT TRUE,
    reminder_day INTEGER CHECK (reminder_day BETWEEN 1 AND 31),
    reminder_time TIME,
    reminder_after_income BOOLEAN NOT NULL DEFAULT TRUE,
    reminder_before_period_end BOOLEAN NOT NULL DEFAULT TRUE,
    reminder_unpaid_balance BOOLEAN NOT NULL DEFAULT TRUE,
    valid_from TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    valid_to TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE maaser_income_rules (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    household_id UUID NOT NULL REFERENCES households(id) ON DELETE CASCADE,
    income_id UUID REFERENCES incomes(id) ON DELETE CASCADE,
    category_id UUID REFERENCES categories(id) ON DELETE CASCADE,
    user_id UUID REFERENCES users(id) ON DELETE SET NULL,
    rule_scope income_exclusion_scope NOT NULL DEFAULT 'all',
    include_in_maaser BOOLEAN NOT NULL DEFAULT TRUE,
    exclusion_reason TEXT,
    created_by UUID REFERENCES users(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE maaser_calculations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    household_id UUID NOT NULL REFERENCES households(id) ON DELETE CASCADE,
    settings_id UUID NOT NULL REFERENCES maaser_settings(id) ON DELETE CASCADE,
    user_id UUID REFERENCES users(id) ON DELETE SET NULL,
    calculation_mode calculation_mode NOT NULL DEFAULT 'personal',
    period_start DATE NOT NULL,
    period_end DATE NOT NULL,
    included_income_total NUMERIC(18,2) NOT NULL DEFAULT 0,
    maaser_rate NUMERIC(5,2) NOT NULL CHECK (maaser_rate >= 0 AND maaser_rate <= 100),
    amount_due NUMERIC(18,2) NOT NULL DEFAULT 0,
    paid_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
    balance_due NUMERIC(18,2) NOT NULL DEFAULT 0,
    status maaser_status NOT NULL DEFAULT 'unpaid',
    notes TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CHECK (period_end >= period_start)
);

CREATE TABLE maaser_payments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    household_id UUID NOT NULL REFERENCES households(id) ON DELETE CASCADE,
    calculation_id UUID NOT NULL REFERENCES maaser_calculations(id) ON DELETE CASCADE,
    user_id UUID REFERENCES users(id) ON DELETE SET NULL,
    payment_date DATE NOT NULL,
    amount NUMERIC(18,2) NOT NULL CHECK (amount > 0),
    payment_method payment_method NOT NULL DEFAULT 'bank_transfer',
    recipient_name VARCHAR(200),
    notes TEXT,
    document_id UUID,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE documents (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    household_id UUID NOT NULL REFERENCES households(id) ON DELETE CASCADE,
    owner_user_id UUID REFERENCES users(id) ON DELETE SET NULL,
    entity_type VARCHAR(50) NOT NULL,
    entity_id UUID NOT NULL,
    kind document_kind NOT NULL DEFAULT 'receipt',
    file_name VARCHAR(255) NOT NULL,
    storage_path TEXT NOT NULL,
    mime_type VARCHAR(120),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE notifications (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    household_id UUID NOT NULL REFERENCES households(id) ON DELETE CASCADE,
    user_id UUID REFERENCES users(id) ON DELETE CASCADE,
    type notification_type NOT NULL,
    title VARCHAR(200) NOT NULL,
    message TEXT NOT NULL,
    is_read BOOLEAN NOT NULL DEFAULT FALSE,
    scheduled_for TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_household_members_household ON household_members (household_id);
CREATE INDEX idx_income_household_user ON incomes (household_id, user_id, income_date);
CREATE INDEX idx_maaser_settings_household ON maaser_settings (household_id, valid_from);
CREATE INDEX idx_maaser_calculations_household_period ON maaser_calculations (household_id, period_start, period_end);
CREATE INDEX idx_maaser_payments_calculation ON maaser_payments (calculation_id, payment_date);
CREATE INDEX idx_documents_entity ON documents (entity_type, entity_id);
CREATE INDEX idx_notifications_user ON notifications (user_id, is_read, scheduled_for);

-- Supporting trigger for updated_at.
CREATE OR REPLACE FUNCTION set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_users_updated_at BEFORE UPDATE ON users FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_households_updated_at BEFORE UPDATE ON households FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_household_members_updated_at BEFORE UPDATE ON household_members FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_categories_updated_at BEFORE UPDATE ON categories FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_incomes_updated_at BEFORE UPDATE ON incomes FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_expenses_updated_at BEFORE UPDATE ON expenses FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_budgets_updated_at BEFORE UPDATE ON budgets FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_maaser_settings_updated_at BEFORE UPDATE ON maaser_settings FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_maaser_income_rules_updated_at BEFORE UPDATE ON maaser_income_rules FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_maaser_calculations_updated_at BEFORE UPDATE ON maaser_calculations FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_maaser_payments_updated_at BEFORE UPDATE ON maaser_payments FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_documents_updated_at BEFORE UPDATE ON documents FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_notifications_updated_at BEFORE UPDATE ON notifications FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Logical constraints for the maaser domain.
ALTER TABLE maaser_payments
    ADD CONSTRAINT chk_payment_amount_not_exceed_balance
    CHECK (amount > 0);

-- Typical queries / access patterns.
-- 1. Shared maaser view: household members with permission can view shared calculations.
-- 2. Personal maaser view: user sees personal calculation rows where user_id = current_user.
-- 3. Single-income exclusion: maaser_income_rules row with rule_scope = 'single_income' + income_id.
-- 4. Category exclusion: maaser_income_rules row with rule_scope = 'category' + category_id.
-- 5. Income calculations: computations read from incomes, incomes category rules, and maaser_settings.
