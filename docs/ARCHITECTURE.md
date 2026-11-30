# Architecture

## Technology Stack
- **Framework**: Ruby on Rails 8.1
- **Database**: PostgreSQL
- **Background Jobs**: Solid Queue
- **Frontend**: HAML, TailwindCSS 4, DaisyUI 5, Hotwire (Turbo + Stimulus)
- **Icons**: heroicons gem
- **Authorization**: Pundit
- **Audit**: PaperTrail
- **Testing**: RSpec, FactoryBot, Capybara
- **Deployment**: Dokku (VM), adhering to 12-factor application principles

## System Design

### 1. Data Model
The application is built around core entities and their financial interactions.

#### Core Entities
- **Owner**: The legal entity owning properties. Maintains an independent invoice sequence. Capable of creating leases directly for owned properties.
- **Property**: A leaseable asset. Supports **Capacity Management** allowing partial leasing (e.g., leasing by area or room count).
- **Tenant**: The lessee.
- **Lease**: The contract connecting Property and Tenant.
  - Manages `start_date`, `duration`, and `end_date`.
  - Manages `payment_due_in` through flexible PostgreSQL `interval` types allowing multiple duration terms.
  - Includes `quantity` (with metrics) and specific `property_schedule` fields.
  - Validates capacity to prevent over-leasing.
  - Handles rent enhancement schedules.

#### Financial Models
- **Invoice**: Generated monthly or for ad-hoc charges (Rent, Security Deposit).
- **InvoiceTemplate**: Per-lease blueprint for generated invoices. Each lease has one or more templates (each producing its own invoice per month), with a generation window (`starts_on`/`ends_on`, defaulting to the lease dates) and payment terms. Template line items carry `{placeholder}` text and a Dentaku arithmetic `amount_expression` over lease/date variables (`rent`, `prorata`, `days_in_month`, …), validated at save time. Formulas are limited to 1,000 characters and numbers below 10^15, may hold only numbers and the template variables, and may use only the documented arithmetic (`+ - * /`, a unary minus, and the `ROUND`, `ROUNDUP` and `ROUNDDOWN` functions with a precision of at most 12); the evaluator re-checks these limits on every evaluation, so a template saved before a limit existed fails safely at generation. Lease creation auto-builds a default template reproducing the classic rent + pro-rated discount output; renewals copy the previous lease's templates. Generation copies evaluated literals onto invoices, so template edits only affect future runs.
- **CreditNote**: Generated for refunds, deposit returns, or corrections.
- **Payment**: Records incoming funds or refunds. Status workflow: `draft` → `confirmed` → `partially_allocated` / `fully_allocated`, or `rejected`.
- **Entry**: Double-entry ledger mechanism acting as the basis for polymorphic settlements representing financial state for properties and leases.
- **Settlement**: Handled via `SettlementService` coordinating interactions between Payments and Invoices/CreditNotes, managing partial vs full allocations. Readjustment services and Rake tasks ensure financial entry balances are maintained accurately.

- **BankStatement / BankTransaction**: An uploaded CSV and its lines. `BankStatementParser` validates the whole file before anything is saved; `ReconciliationMatcher` proposes at most one payment per line (two or more candidates make the line `ambiguous`), and `BankTransaction` enforces the line state machine. A check constraint ties `matched_payment_id` to the `matched`/`confirmed` statuses and a partial unique index stops one payment being linked by two active lines. `Payment` releases any line it no longer qualifies for (after save, and before destroy) in its own transaction. Reconciliation never writes to payments or entries.

#### Polymorphic Settlement Pattern
A `Settleable` interface and `Entry` backing standardizes financial allocations.
- `Payment` can settle multiple `Invoices`.
- `CreditNote` can settle `Invoices` or adjust ledger balances.
- `SettlementService` orchestrates auto-allocation logic.

### 2. Authentication & Authorization (Pundit)
Authentication is dual-mode: browsers sign in via Google OmniAuth and get a session cookie, while scripts authenticate with long-lived API tokens (`Authorization: Bearer lmt_...`, managed on the user's profile page — see [API.md](API.md)). Both paths resolve to the same `current_user`; when an `Authorization` header is present the session is ignored entirely, and an invalid token is a 401 rather than a fallback. Tokens act with the full permissions of their user.

Access is strictly controlled via Policies.
- **Scope Resolution**: Users only see data relevant to them (e.g., Owners see their properties, Tenants see their leases).
- **Contexts**:
  - `User::Admin`: Full access.
  - `User::Owner`: Access to owned properties and related leases/invoices.
  - `User::Tenant`: Access to personal leases and invoices.
  - `User::Anonymous`: Restricted access (mostly Login/Public pages if any).

### 3. Application Patterns
- **Service Objects**: Complex business logic (e.g., `SecurityDepositInvoicer`, `SettlementService`, `TemplateInvoiceGenerator`, the `InvoiceTemplates::*` expression engine, backend data sync migrations) is extracted from models/controllers into `app/services`.
- **Form Objects**: Used for complex inputs like Lease Renewal.
- **Concern Extraction**: Shared logic (like `Lease::rent_calculation`) is modularized in concerns.
- **Data Integrations**: Background processing is heavily utilized (via Solid Queue) to offset generation jobs, scaling independently in production.

### 4. UI Architecture
- **Responsive Layout**: CSS Grid-based page structure with a drawer-based navigation sidebar including specialized nested scopes (e.g., Finance).
- **Dashboard**: Modern chart-driven reporting interfaces powered by Chartkick for visually analyzing finances and occupancy.
- **Data Rendering**: Invoice histories transitioned into robust Lease Statements for precise, chronological ledger views.
- **Card & Table Views**: All resource index pages support switchable card and table views. View preference is persisted per-resource in localStorage.
- **Theming**: DaisyUI v5 CSS variables for light and dark theme support.
- **Show Pages**: Consistent styling with page action buttons across all resources.
- **Icons**: Heroicons gem for consistent iconography.

### 5. Audit Trail
`PaperTrail` is enabled for all key models (`Lease`, `Property`, `Tenant`, `Invoice`).
- A `Versions` table stores the history of changes.
- Changes are surfaced in the UI via the "History" sidebar on show pages.

## Bank statement data handling

A bank statement covers a whole account, so it can contain activity unrelated to rent. The rules for that text:

- The uploaded file is parsed during the request and is not stored (no Active Storage attachment). Only the display filename and the parsed lines are kept.
- Statement text stays out of audit versions: `BankStatement#filename` and `BankTransaction`'s `date`, `amount`, `description` and `reference` are excluded from PaperTrail `object` and `object_changes`.
- Parser errors name the row and a fixed reason, never a cell value, so an error that reaches an error tracker carries no statement content.
- Retention: lines that are not confirmed are deleted 90 days after upload; confirmed lines last as long as their payment. `PurgeBankStatementsJob` runs the deletion daily at 02:00 UTC (`config/recurring.yml`): it deletes each unconfirmed line of a statement uploaded at least 90 days ago, then any such statement left with no lines. A confirmed line that later stops being confirmed goes at the next run, because the 90 days count from upload.
