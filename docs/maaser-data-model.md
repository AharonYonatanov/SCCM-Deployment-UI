# Data model for the family finance and maaser module

## Scope
This document defines the MVP data model for the full system, including:
- users and households
- member permissions and roles
- income, expense, and budget management
- maaser settings, calculations, payments, rules, and reminders
- documents and notifications

## Core entities

### 1. users
Stores authentication and profile data.

Key fields:
- id
- email
- password_hash
- first_name, last_name
- preferred_language (he/en)
- direction (rtl/ltr)
- is_active

### 2. households
Groups users that share financial data within one home.

Key fields:
- id
- name
- currency
- created_by

### 3. household_members
Links users to households and holds permissions.

Required permission fields included in this table:
- can_view_shared_maaser
- can_view_personal_maaser
- can_enable_module
- can_change_rate
- can_change_calculation_method
- can_override_income_exclusion
- can_add_payment
- can_edit_payment
- can_delete_payment
- can_export_reports
- can_view_history

This directly satisfies the requirement for permission fields in `household_members`.

### 4. incomes
Every income entry includes the fields required for maaser logic:
- amount
- gross_amount
- net_amount
- amount_basis
- income_type
- is_shared
- is_personal
- is_included_in_maaser
- maaser_exclusion_reason
- category_id
- user_id
- household_id

### 5. categories
Used for income and expense grouping, and for category-based maaser exclusion.

### 6. maaser_settings
Stores the active maaser configuration for a household and the period-based logic.

Key fields:
- enabled
- custom_rate
- default_rate
- calculation_method
- period_type
- calculation_mode
- reminder_enabled
- reminder_day
- reminder_time
- reminder_after_income
- reminder_before_period_end
- reminder_unpaid_balance
- valid_from / valid_to

### 7. maaser_income_rules
Captures all exclusions and inclusions for incomes by:
- category
- single income
- all income

### 8. maaser_calculations
Stores each calculated maaser period.

Key fields:
- household_id
- settings_id
- user_id
- calculation_mode
- period_start / period_end
- included_income_total
- maaser_rate
- amount_due
- paid_amount
- balance_due
- status

### 9. maaser_payments
Stores multiple partial payments for the same maaser calculation.

Key fields:
- calculation_id
- user_id
- payment_date
- amount
- payment_method
- recipient_name
- notes
- document_id

### 10. documents
Supports receipts and payment proof attachments for expenses and maaser payments.

### 11. notifications
Used for reminders and alerts such as:
- new maaser amount
- unpaid balance
- period reminder
- income added

## Relationship summary
- users -> households: created_by / ownership
- users <-> households: household_members
- households -> categories
- households -> incomes
- households -> expenses
- households -> budgets
- households -> maaser_settings
- households -> maaser_calculations
- households -> maaser_payments
- households -> documents
- households -> notifications
- maaser_settings -> maaser_calculations
- maaser_calculations -> maaser_payments
- incomes -> maaser_income_rules
- categories -> maaser_income_rules

## Permission model
The basic access matrix is represented in `household_members` using explicit boolean flags, while role remains a coarse discriminator.

Example values:
- admin: can view shared maaser, can change rate, can enable module, can delete payment, can export reports
- member: can view personal maaser and add payments when allowed
- restricted: minimal access and no maaser editing rights

## MVP tables requested
The following tables are included in the schema and are the core of the initial version:
- maaser_settings
- maaser_calculations
- maaser_payments
- maaser_income_rules

Additional supporting tables are also included to satisfy the full financial platform and access model:
- users
- households
- household_members
- categories
- incomes
- expenses
- budgets
- documents
- notifications

## Notes
- The schema is Postgres-compatible and works as a migration baseline.
- Because this is an MVP, the model emphasizes clarity and permissions over advanced indexing or multi-tenancy complexity.
- The `maaser` logic can read from `incomes` + `maaser_income_rules` + `maaser_settings` and write results into `maaser_calculations` and `maaser_payments`.
