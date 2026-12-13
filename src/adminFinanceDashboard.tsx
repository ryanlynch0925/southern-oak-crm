import { useEffect, useMemo, useRef, useState, type KeyboardEvent, type ReactNode } from "react";
import {
  createExpense,
  createPayment,
  prepareInvoiceDrafts,
  reversePayment,
  EXPENSE_CATEGORY_VALUES,
  fetchFinanceExpensesSnapshot,
  fetchFinanceOverviewSummary,
  fetchFinancePaymentsSnapshot,
  fetchFinanceRevenueSnapshot,
  type CreateExpenseInput,
  type ExpenseCategory,
  type FinanceExpenseRecord,
  type FinanceOverviewSummary,
  type FinancePaymentRecord,
  type FinanceReceivableRecord,
  type FinanceRevenueRecord,
  type PreparedInvoiceDraft,
} from "./features/admin/services/financeService";
import { canAccessExpenses, canAccessFinance, type AppRole } from "./features/admin/auth/roles";
import type { FrontendJob } from "./features/admin/jobs/jobUtils";

const CARD = {
  background: "var(--admin-card-bg)",
  border: "1px solid var(--admin-border)",
  borderRadius: 16,
  padding: 18,
  boxShadow: "0 10px 28px rgba(15,26,18,.10)",
};

const labelStyle = { display: "block", fontSize: ".74rem", fontWeight: 700, color: "var(--admin-muted)", marginBottom: 6 };
const PAYMENT_METHODS = ["Cash", "Check", "ACH", "Card", "Other"];
const EXPENSE_EMPTY_VALUE = "-";
const LEGACY_FINANCE_PAYMENTS_STORAGE_KEY = "southernOakFinancePayments";
const LEGACY_FINANCE_RECEIVABLES_STORAGE_KEY = "southernOakFinanceReceivables";
const EXPENSE_CATEGORY_LABELS: Record<ExpenseCategory, string> = {
  material: "Material",
  labor: "Labor",
  fuel: "Fuel",
  equipment: "Equipment",
  subcontractor: "Subcontractor",
  dump_fee: "Dump Fee",
  office: "Office",
  software: "Software",
  insurance: "Insurance",
  general: "General",
  other: "Other",
};

const currency = new Intl.NumberFormat("en-US", { style: "currency", currency: "USD" });
const fmtMoney = (value: number) => currency.format(value);
const fmtDate = (value: string) => new Date(`${value}T12:00:00`).toLocaleDateString("en-US", { month: "short", day: "numeric", year: "numeric" });
const todayIso = () => new Intl.DateTimeFormat("sv-SE", {
  timeZone: "America/New_York", year: "numeric", month: "2-digit", day: "2-digit",
}).format(new Date());

function getLocalDateAtNoon(value: string) {
  const [year, month, day] = value.split("-").map(Number);
  return new Date(year, (month || 1) - 1, day || 1, 12, 0, 0, 0);
}

function getTodayLocalDateAtNoon() {
  return getLocalDateAtNoon(todayIso());
}

function isClosedReceivableStatus(status: string | null | undefined) {
  const normalizedStatus = String(status || "").trim().toLowerCase();
  return normalizedStatus === "paid"
    || normalizedStatus === "draft"
    || normalizedStatus === "cancelled"
    || normalizedStatus === "canceled"
    || normalizedStatus === "voided"
    || normalizedStatus === "void";
}

function isOpenReceivable(row: FinanceReceivableRecord) {
  return row.balanceDue > 0 && !isClosedReceivableStatus(row.status);
}

function isPastDue(dueDate: string | null | undefined, balanceDue: number, status?: string | null) {
  if (!dueDate || balanceDue <= 0 || isClosedReceivableStatus(status)) return false;
  const due = getLocalDateAtNoon(dueDate).getTime();
  const today = getTodayLocalDateAtNoon().getTime();
  return due < today;
}

function computeDaysOverdue(dueDate: string | null | undefined, balanceDue: number, status?: string | null) {
  if (!isPastDue(dueDate, balanceDue, status) || !dueDate) return null;
  return Math.max(0, Math.round((getTodayLocalDateAtNoon().getTime() - getLocalDateAtNoon(dueDate).getTime()) / 86400000));
}

function getInitialPaymentDraft(selectedKey = "") {
  return {
    requestId: crypto.randomUUID(),
    receivableKey: selectedKey,
    invoiceProject: "",
    amount: "",
    date: todayIso(),
    method: "Check",
    reference: "",
    notes: "",
  };
}

type PaymentDraft = ReturnType<typeof getInitialPaymentDraft>;
type ReceivableOption = FinanceReceivableRecord & { key: string; label: string };

function getOverdueWarningText(overdueCount: number) {
  if (overdueCount === 0) return "No receivables past due";
  if (overdueCount === 1) return "1 receivable past due";
  return `${overdueCount} receivables past due`;
}

function getExpenseCategoryLabel(category: ExpenseCategory | string) {
  return EXPENSE_CATEGORY_LABELS[category as ExpenseCategory] || EXPENSE_CATEGORY_LABELS.other;
}

function isValidDateInput(value: string) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const [year, month, day] = value.split("-").map(Number);
  const date = new Date(year, month - 1, day);
  return date.getFullYear() === year && date.getMonth() === month - 1 && date.getDate() === day;
}

function toCompactText(value: string, maxLength = 88) {
  const normalized = value.trim();
  if (!normalized) return "";
  return normalized.length <= maxLength
    ? normalized
    : `${normalized.slice(0, maxLength - 1).trimEnd()}...`;
}

function formatPurchaseOrderDisplay(value: string | null | undefined) {
  const trimmed = String(value || "").trim();
  if (!trimmed) return "";
  return /^po\b/i.test(trimmed) ? trimmed : `PO ${trimmed}`;
}

function formatPaymentMethodDisplay(value: string | null | undefined) {
  const trimmed = String(value || "").trim();
  if (!trimmed) return "";

  const normalized = trimmed.toLowerCase();
  const commonLabels: Record<string, string> = {
    cash: "Cash",
    card: "Card",
    check: "Check",
    ach: "ACH",
    "credit card": "Credit Card",
    "debit card": "Debit Card",
    "bank transfer": "Bank Transfer",
  };

  if (commonLabels[normalized]) {
    return commonLabels[normalized];
  }

  return normalized
    .split(/\s+/)
    .filter(Boolean)
    .map((part) => /^[a-z]+$/i.test(part)
      ? part.charAt(0).toUpperCase() + part.slice(1)
      : part.toUpperCase())
    .join(" ");
}

function isValidMoneyAmount(value: string) {
  const trimmed = value.trim();
  if (!/^\d+(\.\d{1,2})?$/.test(trimmed)) {
    return false;
  }

  const numeric = Number(trimmed);
  return Number.isFinite(numeric) && numeric > 0 && numeric < 10000000000;
}

function getExpenseAmountError(value: string) {
  if (!value.trim()) {
    return "Enter an expense amount.";
  }

  if (!isValidMoneyAmount(value)) {
    return "Enter a positive amount with up to two decimals. Exponents and + / - values are not allowed.";
  }

  return "";
}

function formatExpenseJobOption(job: FrontendJob) {
  if (job.schedule_type === "builder_slab") {
    return [
      job.builder_name || job.name,
      job.community ? `Community ${job.community}` : "",
      job.lot_number ? `Lot ${job.lot_number}` : "",

    ].filter(Boolean).join(" / ");
  }

  return [
    job.customer_name || job.name,
    job.job_type || "Job",
    formatPurchaseOrderDisplay(job.work_order_number),
  ].filter(Boolean).join(" • ");
}

function getExpenseJobDisplay(job: FrontendJob | null | undefined) {
  if (!job) {
    return {
      title: "Unknown job",
      subtitle: "Linked job record is unavailable",
    };
  }

  if (job.schedule_type === "builder_slab") {
    return {
      title: [job.builder_name || job.name, job.community || "", job.lot_number ? `Lot ${job.lot_number}` : ""].filter(Boolean).join(" / "),
      subtitle: "Builder lot",
    };
  }

  return {
    title: job.customer_name || job.name || "Residential job",
    subtitle: [job.job_type || "", formatPurchaseOrderDisplay(job.work_order_number)].filter(Boolean).join(" • ") || "Residential job",
  };
}

function hasOverviewSummaryData(summary: FinanceOverviewSummary | null) {
  if (!summary) return false;
  return summary.billedTotal > 0 || summary.totalRevenue > 0
    || summary.unpaidBalance > 0
    || (summary.totalExpenses != null && summary.totalExpenses > 0)
    || (summary.cashLessExpenses != null && summary.cashLessExpenses !== 0);
}

function SectionCard({
  title,
  subtitle,
  action,
  footer,
  children,
  className = "",
  onCardClick,
}: {
  title: string;
  subtitle?: string;
  action?: ReactNode;
  footer?: ReactNode;
  children: ReactNode;
  className?: string;
  onCardClick?: () => void;
}) {
  const handleKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    if (!onCardClick) {
      return;
    }
    if (event.key === "Enter" || event.key === " ") {
      event.preventDefault();
      onCardClick();
    }
  };

  return (
    <div
      style={CARD}
      className={className}
      onClick={onCardClick}
      onKeyDown={handleKeyDown}
      role={onCardClick ? "button" : undefined}
      tabIndex={onCardClick ? 0 : undefined}
    >
      <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: 12, marginBottom: 14, flexWrap: "wrap" }}>
        <div>
          <div style={{ fontSize: "1rem", fontWeight: 700, color: "var(--admin-text)" }}>{title}</div>
          {subtitle && <div style={{ fontSize: ".8rem", color: "var(--admin-muted)", marginTop: 2 }}>{subtitle}</div>}
        </div>
        {action}
      </div>
      <div className="finance-section-card-body">{children}</div>
      {footer && <div className="finance-section-card-footer">{footer}</div>}
    </div>
  );
}

function FinanceTable({ columns, rows, renderRow }: { columns: string[]; rows: any[]; renderRow: (row: any) => React.ReactNode }) {
  return (
    <div style={{ overflowX: "auto" }}>
      <table style={{ width: "100%", borderCollapse: "collapse", minWidth: 760 }}>
        <thead>
          <tr style={{ textAlign: "left", color: "var(--admin-muted)", fontSize: ".72rem", textTransform: "uppercase", letterSpacing: ".04em" }}>
            {columns.map(column => <th key={column} style={{ padding: "10px 12px", borderBottom: "1px solid var(--admin-border)" }}>{column}</th>)}
          </tr>
        </thead>
        <tbody>{rows.map(renderRow)}</tbody>
      </table>
    </div>
  );
}

function FinanceEmptyState({ message }: { message: string }) {
  return (
    <div style={{ padding: "18px 12px", color: "var(--admin-muted)", textAlign: "center" }}>
      {message}
    </div>
  );
}

function statusBadge(status: string) {
  const map: Record<string, { color: string; background: string }> = {
    Paid: { color: "#25603C", background: "#DFF0E5" },
    Partial: { color: "#8A6A12", background: "#F8F1D9" },
    Unpaid: { color: "#7B5E12", background: "#F7EFD5" },
    Sent: { color: "#275A85", background: "#E2ECF4" },
    Draft: { color: "#5C6572", background: "#EEF1F4" },
    Overdue: { color: "#A14B40", background: "#F9E8E4" },
    Cancelled: { color: "#7B7D7D", background: "#F2F3F4" },
  };
  return map[status] || { color: "var(--admin-text)", background: "var(--admin-card-soft)" };
}

function PaymentSummaryCards({
  receivablesData,
  paymentsData,
}: {
  receivablesData: FinanceReceivableRecord[];
  paymentsData: FinancePaymentRecord[];
}) {
  const openInvoices = receivablesData.filter(isOpenReceivable);
  const outstandingBalance = openInvoices.reduce((sum, row) => sum + row.balanceDue, 0);
  const pastDueCount = openInvoices.filter(row => isPastDue(row.dueDate, row.balanceDue, row.status)).length;
  const collectedPayments = paymentsData.filter(row => !row.reversedAt);
  const collected = collectedPayments.reduce((sum, row) => sum + row.amount, 0);

  return (
    <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit,minmax(180px,1fr))", gap: 14 }}>
      {[
        { label: "Outstanding Balance", value: fmtMoney(outstandingBalance), subtitle: `${openInvoices.length} open invoices` },
        { label: "Cash Collected", value: fmtMoney(collected), subtitle: `${collectedPayments.length} active payment entries` },
        { label: "Past Due", value: String(pastDueCount), subtitle: "Invoices needing follow-up" },
        { label: "Open Invoices", value: String(openInvoices.length), subtitle: "Current balances due" },
      ].map(card => (
        <div key={card.label} className="finance-kpi-card">
          <div className="finance-kpi-label">{card.label}</div>
          <div className="finance-kpi-value" style={{ marginTop: 10 }}>{card.value}</div>
          <div className="finance-kpi-subtitle">{card.subtitle}</div>
        </div>
      ))}
    </div>
  );
}

function AddPaymentModal({
  receivableOptions,
  draft,
  errors,
  saving,
  onChange,
  onClose,
  onSave,
}: {
  receivableOptions: ReceivableOption[];
  draft: PaymentDraft;
  errors: string[];
  saving: boolean;
  onChange: (field: string, value: string) => void;
  onClose: () => void;
  onSave: () => void;
}) {
  const selected = receivableOptions.find(option => option.key === draft.receivableKey);
  const validAmount = isValidMoneyAmount(draft.amount);
  const saveDisabled = saving || !selected || !validAmount || !isValidDateInput(draft.date);
  const validationMessages = errors.length > 0
    ? errors
    : [
        !draft.receivableKey ? "Select a customer/job." : "",
        !draft.amount ? "Enter a payment amount." : "",
        draft.amount && !validAmount ? "Enter a positive amount with up to two decimal places." : "",
        !draft.date ? "Enter a payment date." : "",
      ].filter(Boolean);

  return (
    <div className="finance-modal-overlay" onClick={onClose}>
      <div className="finance-modal-shell" onClick={event => event.stopPropagation()}>
        <div className="finance-modal-header">
          <div>
            <div className="finance-modal-title">Add Payment</div>
            <div className="finance-modal-subtitle">Record a payment already received against an issued invoice.</div>
          </div>
          <button className="finance-modal-close" onClick={onClose} aria-label="Close add payment modal">x</button>
        </div>
        <div className="finance-modal-body">
          <div className="finance-payment-form-grid">
            <div className="finance-payment-field finance-payment-field--full">
              <label style={labelStyle} htmlFor="payment-invoice">Customer / Job</label>
              <select id="payment-invoice" value={draft.receivableKey} onChange={e => onChange("receivableKey", e.target.value)} className="finance-select">
                <option value="">Select a customer/job</option>
                {receivableOptions.map(option => (
                  <option key={option.key} value={option.key}>{option.label}</option>
                ))}
              </select>
            </div>
            <div className="finance-payment-field">
              <label style={labelStyle}>Invoice / Project</label>
              <input value={draft.invoiceProject} readOnly className="finance-payment-input" />
            </div>
            <div className="finance-payment-field">
              <label style={labelStyle} htmlFor="payment-amount">Payment Amount</label>
              <input id="payment-amount" type="text" inputMode="decimal" value={draft.amount} onChange={e => onChange("amount", e.target.value)} className="finance-payment-input" />
            </div>
            <div className="finance-payment-field">
              <label style={labelStyle}>Payment Date</label>
              <input type="date" value={draft.date} onChange={e => onChange("date", e.target.value)} className="finance-payment-input" />
            </div>
            <div className="finance-payment-field">
              <label style={labelStyle}>Payment Method</label>
              <select value={draft.method} onChange={e => onChange("method", e.target.value)} className="finance-select">
                {PAYMENT_METHODS.map(method => <option key={method}>{method}</option>)}
              </select>
            </div>
            <div className="finance-payment-field">
              <label style={labelStyle}>Reference / Check Number</label>
              <input value={draft.reference} onChange={e => onChange("reference", e.target.value)} className="finance-payment-input" />
            </div>
            <div className="finance-payment-field finance-payment-field--full">
              <label style={labelStyle}>Notes</label>
              <textarea value={draft.notes} onChange={e => onChange("notes", e.target.value)} className="finance-payment-textarea" rows={4} />
            </div>
          </div>
          {validationMessages.length > 0 && (
            <div className="finance-modal-error">
              {validationMessages.map(error => <div key={error}>{error}</div>)}
            </div>
          )}
          <div className="finance-modal-actions">
            <button className="oak-button oak-button--outline" style={{ minHeight: 42, padding: "8px 14px", borderRadius: 10, fontWeight: 700, cursor: "pointer", fontFamily: "inherit" }} onClick={onClose}>
              Cancel
            </button>
            <button className="oak-button oak-button--primary" style={{ minHeight: 42, padding: "8px 14px", borderRadius: 10, fontWeight: 700, cursor: saveDisabled ? "not-allowed" : "pointer", fontFamily: "inherit", border: "none", opacity: saveDisabled ? 0.6 : 1 }} onClick={onSave} disabled={saveDisabled}>
              {saving ? "Saving..." : "Save Payment"}
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}

type ExpenseDraft = {
  expenseDate: string;
  category: ExpenseCategory | "";
  vendor: string;
  description: string;
  amount: string;
  paymentMethod: string;
  jobId: string;
  notes: string;
  receiptUrl: string;
};

type ExpenseDraftErrors = Partial<Record<keyof ExpenseDraft | "general", string>>;

type ExpenseJobOption = {
  value: string;
  label: string;
};

function getInitialExpenseDraft() {
  return {
    expenseDate: todayIso(),
    category: "",
    vendor: "",
    description: "",
    amount: "",
    paymentMethod: "",
    jobId: "",
    notes: "",
    receiptUrl: "",
  } satisfies ExpenseDraft;
}

function InlineFieldError({ message }: { message?: string }) {
  if (!message) return null;
  return <div style={{ marginTop: 6, fontSize: ".76rem", color: "#A14B40", fontWeight: 600 }}>{message}</div>;
}

function ExpensesSummaryCards({ expenses }: { expenses: FinanceExpenseRecord[] }) {
  const totalExpenses = expenses.reduce((sum, row) => sum + Number(row.amount || 0), 0);
  const jobLinkedExpenses = expenses
    .filter((row) => !!row.jobId)
    .reduce((sum, row) => sum + Number(row.amount || 0), 0);
  const generalOverhead = expenses
    .filter((row) => !row.jobId)
    .reduce((sum, row) => sum + Number(row.amount || 0), 0);

  return (
    <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit,minmax(180px,1fr))", gap: 14 }}>
      {[
        { label: "Total Expenses", value: fmtMoney(totalExpenses), subtitle: "All loaded expense rows" },
        { label: "Expense Count", value: String(expenses.length), subtitle: "Recorded expense entries" },
        { label: "Job-Linked Expenses", value: fmtMoney(jobLinkedExpenses), subtitle: "Expenses tied to jobs" },
        { label: "General Overhead", value: fmtMoney(generalOverhead), subtitle: "Expenses without a job link" },
      ].map((card) => (
        <div key={card.label} className="finance-kpi-card">
          <div className="finance-kpi-label">{card.label}</div>
          <div className="finance-kpi-value" style={{ marginTop: 10 }}>{card.value}</div>
          <div className="finance-kpi-subtitle">{card.subtitle}</div>
        </div>
      ))}
    </div>
  );
}

function ExpensesList({
  expenses,
  jobsById,
}: {
  expenses: FinanceExpenseRecord[];
  jobsById: Map<string, FrontendJob>;
}) {
  return (
    <div style={{ display: "flex", flexDirection: "column", gap: 12 }}>
      {expenses.map((row) => {
        const linkedJob = row.jobId ? jobsById.get(row.jobId) : null;
        const jobDisplay = row.jobId
          ? getExpenseJobDisplay(linkedJob)
          : { title: "General overhead", subtitle: "Not linked to a job" };

        return (
          <div
            key={row.id}
            style={{
              border: "1px solid var(--admin-border)",
              borderRadius: 14,
              background: "var(--admin-card-bg)",
              padding: 14,
              display: "grid",
              gridTemplateColumns: "repeat(auto-fit,minmax(140px,1fr))",
              gap: 12,
            }}
          >
            {[
              { label: "Expense Date", value: fmtDate(row.expenseDate) },
              { label: "Category", value: getExpenseCategoryLabel(row.category) },
              { label: "Vendor", value: row.vendor || EXPENSE_EMPTY_VALUE },
              {
                label: "Description",
                value: row.description || EXPENSE_EMPTY_VALUE,
                secondary: [toCompactText(row.notes), row.receiptUrl ? "Receipt attached" : ""].filter(Boolean).join(" • "),
              },
              {
                label: "Job",
                value: jobDisplay.title,
                secondary: jobDisplay.subtitle,
              },
              { label: "Amount", value: fmtMoney(row.amount) },
              { label: "Payment Method", value: formatPaymentMethodDisplay(row.paymentMethod) || EXPENSE_EMPTY_VALUE },
            ].map((cell) => (
              <div key={`${row.id}-${cell.label}`} style={{ minWidth: 0 }}>
                <div style={{ fontSize: ".72rem", fontWeight: 700, color: "var(--admin-muted)", textTransform: "uppercase", letterSpacing: ".04em" }}>
                  {cell.label}
                </div>
                <div style={{ marginTop: 6, fontWeight: 700, color: "var(--admin-text)", lineHeight: 1.35 }}>
                  {cell.value}
                </div>
                {cell.secondary && (
                  <div style={{ marginTop: 4, fontSize: ".78rem", color: "var(--admin-muted)", lineHeight: 1.4 }}>
                    {cell.secondary}
                  </div>
                )}
              </div>
            ))}
          </div>
        );
      })}
    </div>
  );
}

function AddExpenseModal({
  draft,
  errors,
  jobOptions,
  jobsLoading,
  onChange,
  onClose,
  onSave,
}: {
  draft: ExpenseDraft;
  errors: ExpenseDraftErrors;
  jobOptions: ExpenseJobOption[];
  jobsLoading: boolean;
  onChange: (field: keyof ExpenseDraft, value: string) => void;
  onClose: () => void;
  onSave: () => void;
}) {
  const amountError = errors.amount || "";
  const saveDisabled = !draft.expenseDate
    || !draft.category
    || !draft.description.trim()
    || !draft.amount;

  return (
    <div className="finance-modal-overlay" onClick={onClose}>
      <div className="finance-modal-shell" onClick={(event) => event.stopPropagation()}>
        <div className="finance-modal-header">
          <div>
            <div className="finance-modal-title">Add Expense</div>
            <div className="finance-modal-subtitle">Record a live business expense with optional job linkage.</div>
          </div>
          <button className="finance-modal-close" onClick={onClose} aria-label="Close add expense modal">x</button>
        </div>
        <div className="finance-modal-body">
          <div className="finance-payment-form-grid">
            <div className="finance-payment-field">
              <label style={labelStyle}>Expense Date</label>
              <input type="date" value={draft.expenseDate} onChange={(event) => onChange("expenseDate", event.target.value)} className="finance-payment-input" />
              <InlineFieldError message={errors.expenseDate} />
            </div>
            <div className="finance-payment-field">
              <label style={labelStyle} htmlFor="expense-category">Category</label>
              <select id="expense-category" value={draft.category} onChange={(event) => onChange("category", event.target.value)} className="finance-select">
                <option value="">Select a category</option>
                {EXPENSE_CATEGORY_VALUES.map((category) => (
                  <option key={category} value={category}>{getExpenseCategoryLabel(category)}</option>
                ))}
              </select>
              <InlineFieldError message={errors.category} />
            </div>
            <div className="finance-payment-field finance-payment-field--full">
              <label style={labelStyle} htmlFor="expense-description">Description</label>
              <input id="expense-description" value={draft.description} onChange={(event) => onChange("description", event.target.value)} className="finance-payment-input" />
              <InlineFieldError message={errors.description} />
            </div>
            <div className="finance-payment-field">
              <label style={labelStyle} htmlFor="expense-amount">Amount</label>
              <input id="expense-amount" type="text" inputMode="decimal" value={draft.amount} onChange={(event) => onChange("amount", event.target.value)} className="finance-payment-input" />
              <InlineFieldError message={amountError} />
            </div>
            <div className="finance-payment-field">
              <label style={labelStyle}>Vendor</label>
              <input value={draft.vendor} onChange={(event) => onChange("vendor", event.target.value)} className="finance-payment-input" />
            </div>
            <div className="finance-payment-field">
              <label style={labelStyle}>Payment Method</label>
              <input value={draft.paymentMethod} onChange={(event) => onChange("paymentMethod", event.target.value)} className="finance-payment-input" />
            </div>
            <div className="finance-payment-field">
              <label style={labelStyle}>Job</label>
              <select value={draft.jobId} onChange={(event) => onChange("jobId", event.target.value)} className="finance-select" disabled={jobsLoading}>
                <option value="">No job / General overhead</option>
                {jobOptions.map((option) => (
                  <option key={option.value} value={option.value}>{option.label}</option>
                ))}
              </select>
              {jobsLoading && <div style={{ marginTop: 6, fontSize: ".76rem", color: "var(--admin-muted)" }}>Loading job options...</div>}
            </div>
            <div className="finance-payment-field">
              <label style={labelStyle}>Receipt URL</label>
              <input value={draft.receiptUrl} onChange={(event) => onChange("receiptUrl", event.target.value)} className="finance-payment-input" />
            </div>
            <div className="finance-payment-field finance-payment-field--full">
              <label style={labelStyle}>Notes</label>
              <textarea value={draft.notes} onChange={(event) => onChange("notes", event.target.value)} className="finance-payment-textarea" rows={4} />
            </div>
          </div>
          {errors.general && (
            <div className="finance-modal-error">
              <div>{errors.general}</div>
            </div>
          )}
          <div className="finance-modal-actions">
            <button className="oak-button oak-button--outline" style={{ minHeight: 42, padding: "8px 14px", borderRadius: 10, fontWeight: 700, cursor: "pointer", fontFamily: "inherit" }} onClick={onClose}>
              Cancel
            </button>
            <button className="oak-button oak-button--primary" style={{ minHeight: 42, padding: "8px 14px", borderRadius: 10, fontWeight: 700, cursor: saveDisabled ? "not-allowed" : "pointer", fontFamily: "inherit", border: "none", opacity: saveDisabled ? 0.6 : 1 }} onClick={onSave} disabled={saveDisabled}>
              Save Expense
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}

function ExpensesView({
  expenses,
  jobsById,
  jobsLoading,
  isLoading,
  loadError,
  onRetry,
  onOpenExpenseModal,
}: {
  expenses: FinanceExpenseRecord[];
  jobsById: Map<string, FrontendJob>;
  jobsLoading: boolean;
  isLoading: boolean;
  loadError: string | null;
  onRetry: () => void;
  onOpenExpenseModal: () => void;
}) {
  return (
    <div style={{ display: "flex", flexDirection: "column", gap: 16 }}>
      <div style={{ display: "flex", flexDirection: "column", gap: 14 }}>
        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: 12, flexWrap: "wrap" }}>
          <div>
            <div style={{ fontSize: "1.02rem", fontWeight: 800, color: "var(--admin-text)" }}>Expenses</div>
            <div style={{ fontSize: ".8rem", color: "var(--admin-muted)", marginTop: 2 }}>All-time business expenses pulled live from Supabase.</div>
          </div>
          <button className="oak-button oak-button--primary" style={{ minHeight: 42, padding: "8px 14px", borderRadius: 10, fontWeight: 700, cursor: "pointer", fontFamily: "inherit", border: "none" }} onClick={onOpenExpenseModal}>
            <i className="ti ti-plus" style={{ marginRight: 6 }} aria-hidden="true" />
            Add Expense
          </button>
        </div>
        {!isLoading && !loadError && <ExpensesSummaryCards expenses={expenses} />}
      </div>

      {isLoading ? (
        <SectionCard title="Loading Expenses" subtitle="Fetching live expenses from Supabase.">
          <FinanceEmptyState message="Loading expense records..." />
        </SectionCard>
      ) : loadError ? (
        <SectionCard
          title="Unable to Load Expenses"
          subtitle="The expense list could not be loaded."
          action={(
            <button className="oak-button oak-button--outline" style={{ minHeight: 36, padding: "6px 12px", borderRadius: 10, fontWeight: 700, cursor: "pointer", fontFamily: "inherit" }} onClick={onRetry}>
              Retry
            </button>
          )}
        >
          <FinanceEmptyState message={loadError} />
        </SectionCard>
      ) : expenses.length === 0 ? (
        <SectionCard title="Expense History" subtitle="All-time expenses from Supabase.">
          <FinanceEmptyState message="No expenses recorded yet." />
        </SectionCard>
      ) : (
        <SectionCard title="Expense History" subtitle={jobsLoading ? "All-time expenses from Supabase. Jobs are still loading for linked labels." : "All-time expenses from Supabase."}>
          <ExpensesList expenses={expenses} jobsById={jobsById} />
        </SectionCard>
      )}
    </div>
  );
}

function FinanceHeaderCard({
  financeView,
  overdueWarningText,
  canViewExpenses,
  onFinanceViewChange,
}: {
  financeView: string;
  overdueWarningText: string;
  canViewExpenses: boolean;
  onFinanceViewChange: (value: string) => void;
}) {
  return (
    <div style={CARD}>
      <div style={{ display: "flex", justifyContent: "space-between", gap: 16, alignItems: "flex-start", flexWrap: "wrap", marginBottom: 16 }}>
        <div>
          <div style={{ fontSize: "1.12rem", fontWeight: 800, color: "var(--admin-text)" }}>Finance Dashboard</div>
          <div style={{ fontSize: ".82rem", color: "var(--admin-muted)", marginTop: 4 }}>{canViewExpenses ? "All-time invoices, receipts and recorded expenses." : "All-time invoices, receipts and receivables."}</div>
        </div>
        <div className="finance-warning-note">{overdueWarningText}</div>
      </div>

      <div className="finance-tab-row">
        {[
          { id: "overview", label: "Overview" },
          { id: "revenue", label: "Revenue" },
          { id: "payments", label: "Payments" },
          ...(canViewExpenses ? [{ id: "expenses", label: "Expenses" }] : []),
          { id: "reports", label: "Reports" },
        ].map(item => (
          <button
            key={item.id}
            className="finance-tab-button"
            onClick={() => onFinanceViewChange(item.id)}
            style={{
              border: `1px solid ${financeView === item.id ? "rgba(199,164,93,.38)" : "var(--admin-border)"}`,
              background: financeView === item.id ? "rgba(199,164,93,.14)" : "var(--admin-card-bg)",
              color: financeView === item.id ? "var(--oak-gold)" : "var(--admin-text)",
            }}
          >
            {item.label}
          </button>
        ))}
      </div>
    </div>
  );
}

function OverviewKpiGrid({
  summary,
  canViewExpenses,
}: {
  summary: FinanceOverviewSummary;
  canViewExpenses: boolean;
}) {
  const overviewKpis = [
    { id: "invoiced", label: "Billed Amount", subtitle: "Issued invoices", value: summary.billedTotal, icon: "ti-file-invoice" },
    { id: "collected-revenue", label: "Cash Collected", subtitle: "Recorded receipts after reversals", value: summary.totalRevenue, icon: "ti-credit-card-pay" },
    { id: "outstanding-receivables", label: "Outstanding Receivables", subtitle: "Open invoice balances", value: summary.unpaidBalance, icon: "ti-alert-circle" },
    ...(canViewExpenses && summary.totalExpenses != null && summary.cashLessExpenses != null
      ? [
          { id: "total-expenses", label: "Total Expenses", subtitle: "Recorded business expenses", value: summary.totalExpenses, icon: "ti-receipt-2" },
          { id: "net-profit", label: "Cash Less Recorded Expenses", subtitle: "Collected receipts less recorded expenses", value: summary.cashLessExpenses, icon: "ti-chart-bar" },
        ]
      : []),
  ];

  return (
    <div className="finance-kpi-grid">
      {overviewKpis.map(item => (
        <div key={item.id} className="finance-kpi-card">
          <div className="finance-kpi-header">
            <div className="finance-kpi-icon">
              <i className={`ti ${item.icon}`} style={{ fontSize: 18 }} aria-hidden="true" />
            </div>
            <div className="finance-kpi-label">{item.label}</div>
          </div>
          <div className="finance-kpi-value">{fmtMoney(item.value)}</div>
          <div className="finance-kpi-subtitle">{item.subtitle}</div>
        </div>
      ))}
    </div>
  );
}

type RevenueDisplayRecord = {
  invoiceId: string;
  invoiceNumber: string;
  invoiceDate: string;
  dueDate: string | null;
  customerJob: string;
  context: string;
  contextNote: string;
  totalAmount: number;
  amountPaid: number;
  balanceDue: number;
  statusLabel: string;
  badgeTone: { color: string; background: string };
  daysOverdue: number | null;
};

function buildRevenueDisplayRecord(
  item: FinanceRevenueRecord,
  linkedJob: FrontendJob | undefined
): RevenueDisplayRecord {
  const daysOverdue = computeDaysOverdue(item.dueDate, item.balanceDue, item.rawStatus || item.statusLabel);
  const badgeTone = daysOverdue !== null ? statusBadge("Overdue") : statusBadge(item.statusLabel);

  if (linkedJob?.schedule_type === "builder_slab") {
    const customerJob = linkedJob.builder_name || linkedJob.name || item.customerName || "Builder invoice";
    const context = [
      linkedJob.community ? `Community ${linkedJob.community}` : "",
      linkedJob.lot_number ? `Lot ${linkedJob.lot_number}` : "",
      linkedJob.name && linkedJob.name !== customerJob ? linkedJob.name : "",
    ].filter(Boolean).join(" • ") || "Builder lot / job";

    return {
      invoiceId: item.invoiceId,
      invoiceNumber: item.invoiceNumber,
      invoiceDate: item.invoiceDate,
      dueDate: item.dueDate,
      customerJob,
      context,
      contextNote: "",
      totalAmount: item.totalAmount,
      amountPaid: item.amountPaid,
      balanceDue: item.balanceDue,
      statusLabel: item.statusLabel,
      badgeTone,
      daysOverdue,
    };
  }

  if (linkedJob) {
    const customerJob = linkedJob.customer_name || item.customerName || linkedJob.name || "Residential job";
    const context = linkedJob.job_type || linkedJob.name || "Residential job";
    const contextNote = [
      linkedJob.name && linkedJob.name !== customerJob && linkedJob.name !== context ? linkedJob.name : "",
      formatPurchaseOrderDisplay(linkedJob.work_order_number),
    ].filter(Boolean).join(" • ");

    return {
      invoiceId: item.invoiceId,
      invoiceNumber: item.invoiceNumber,
      invoiceDate: item.invoiceDate,
      dueDate: item.dueDate,
      customerJob,
      context,
      contextNote,
      totalAmount: item.totalAmount,
      amountPaid: item.amountPaid,
      balanceDue: item.balanceDue,
      statusLabel: item.statusLabel,
      badgeTone,
      daysOverdue,
    };
  }

  return {
    invoiceId: item.invoiceId,
    invoiceNumber: item.invoiceNumber,
    invoiceDate: item.invoiceDate,
    dueDate: item.dueDate,
    customerJob: item.customerName || item.invoiceNumber || "Invoice",
    context: item.jobId ? "Linked job unavailable" : "Invoice not linked to a job",
    contextNote: "",
    totalAmount: item.totalAmount,
    amountPaid: item.amountPaid,
    balanceDue: item.balanceDue,
    statusLabel: item.statusLabel,
    badgeTone,
    daysOverdue,
  };
}

function RevenueItemsList({
  revenueItems,
  jobsById,
}: {
  revenueItems: FinanceRevenueRecord[];
  jobsById: Map<string, FrontendJob>;
}) {
  const displayItems = useMemo(
    () => revenueItems.map((item) => buildRevenueDisplayRecord(item, item.jobId ? jobsById.get(item.jobId) : undefined)),
    [jobsById, revenueItems]
  );

  return (
    <div style={{ display: "flex", flexDirection: "column", gap: 12 }}>
      {displayItems.map((item) => (
        <div
          key={item.invoiceId}
          style={{
            border: "1px solid var(--admin-border)",
            borderRadius: 14,
            background: "var(--admin-card-bg)",
            padding: 14,
            display: "grid",
            gridTemplateColumns: "repeat(auto-fit,minmax(140px,1fr))",
            gap: 12,
          }}
        >
          {[
            { label: item.statusLabel === "Draft" ? "Draft Date" : "Invoice Date", value: fmtDate(item.invoiceDate) },
            { label: "Invoice Number", value: item.invoiceNumber || EXPENSE_EMPTY_VALUE },
            { label: "Customer / Job", value: item.customerJob },
            {
              label: "Job Type / Builder Context",
              value: item.context,
              secondary: item.contextNote || "",
            },
            { label: "Original Amount", value: fmtMoney(item.totalAmount) },
            { label: "Amount Paid", value: fmtMoney(item.amountPaid) },
            { label: "Balance Due", value: ["Draft", "Cancelled"].includes(item.statusLabel) ? "-" : fmtMoney(item.balanceDue) },
            {
              label: "Due Date",
              value: item.dueDate ? fmtDate(item.dueDate) : EXPENSE_EMPTY_VALUE,
              secondary: item.daysOverdue === null ? "" : `${item.daysOverdue} day${item.daysOverdue === 1 ? "" : "s"} overdue`,
            },
          ].map((cell) => (
            <div key={`${item.invoiceId}-${cell.label}`} style={{ minWidth: 0 }}>
              <div style={{ fontSize: ".72rem", fontWeight: 700, color: "var(--admin-muted)", textTransform: "uppercase", letterSpacing: ".04em" }}>
                {cell.label}
              </div>
              <div style={{ marginTop: 6, fontWeight: cell.label === "Balance Due" || cell.label === "Original Amount" ? 700 : 600, color: "var(--admin-text)", lineHeight: 1.35 }}>
                {cell.value}
              </div>
              {cell.secondary && (
                <div style={{ marginTop: 4, fontSize: ".78rem", color: "var(--admin-muted)", lineHeight: 1.4 }}>
                  {cell.secondary}
                </div>
              )}
            </div>
          ))}
          <div style={{ minWidth: 0 }}>
            <div style={{ fontSize: ".72rem", fontWeight: 700, color: "var(--admin-muted)", textTransform: "uppercase", letterSpacing: ".04em" }}>
              Status
            </div>
            <div style={{ marginTop: 6 }}>
              <span style={{ display: "inline-block", padding: "4px 10px", borderRadius: 999, background: item.badgeTone.background, color: item.badgeTone.color, fontSize: ".74rem", fontWeight: 700 }}>
                {item.statusLabel}
              </span>
            </div>
            {item.daysOverdue !== null && (
              <div style={{ marginTop: 4, fontSize: ".78rem", color: "#A14B40", lineHeight: 1.4 }}>
                Past due
              </div>
            )}
          </div>
        </div>
      ))}
    </div>
  );
}

function RevenueView({
  revenueItems,
  jobsById,
  jobsLoading,
  isLoading,
  loadError,
  onRetry,
}: {
  revenueItems: FinanceRevenueRecord[];
  jobsById: Map<string, FrontendJob>;
  jobsLoading: boolean;
  isLoading: boolean;
  loadError: string | null;
  onRetry: () => void;
}) {
  return (
    <div style={{ display: "flex", flexDirection: "column", gap: 16 }}>
      <div style={{ display: "flex", flexDirection: "column", gap: 14 }}>
        <div>
          <div style={{ fontSize: "1.02rem", fontWeight: 800, color: "var(--admin-text)" }}>Revenue & Receivables</div>
          <div style={{ fontSize: ".8rem", color: "var(--admin-muted)", marginTop: 2 }}>All-time invoice records backed by live Supabase invoice and payment data.</div>
        </div>
      </div>

      {isLoading ? (
        <SectionCard title="Loading Revenue" subtitle="Fetching live invoice balances from Supabase.">
          <FinanceEmptyState message="Loading invoice revenue and receivables..." />
        </SectionCard>
      ) : loadError ? (
        <SectionCard
          title="Unable to Load Revenue"
          subtitle="The live revenue list could not be loaded."
          action={(
            <button className="oak-button oak-button--outline" style={{ minHeight: 36, padding: "6px 12px", borderRadius: 10, fontWeight: 700, cursor: "pointer", fontFamily: "inherit" }} onClick={onRetry}>
              Retry
            </button>
          )}
        >
          <FinanceEmptyState message={loadError} />
        </SectionCard>
      ) : revenueItems.length === 0 ? (
        <SectionCard title="Revenue Items" subtitle="All-time invoices from Supabase.">
          <FinanceEmptyState message="No invoices or revenue items are available yet." />
        </SectionCard>
      ) : (
        <SectionCard title="Revenue Items" subtitle={jobsLoading ? "All-time invoices from Supabase. Jobs are still loading for richer builder and PO labels." : "All-time invoices from Supabase."}>
          <RevenueItemsList revenueItems={revenueItems} jobsById={jobsById} />
        </SectionCard>
      )}
    </div>
  );
}

function PaymentsView({
  receivablesData,
  paymentsData,
  isLoading,
  loadError,
  onRetry,
  onOpenPaymentModal,
  onReversePayment,
}: {
  receivablesData: FinanceReceivableRecord[];
  paymentsData: FinancePaymentRecord[];
  isLoading: boolean;
  loadError: string | null;
  onRetry: () => void;
  onOpenPaymentModal: (receivableKey?: string) => void;
  onReversePayment: (payment: FinancePaymentRecord) => void;
}) {
  return (
    <div style={{ display: "flex", flexDirection: "column", gap: 16 }}>
      <div style={{ display: "flex", flexDirection: "column", gap: 14 }}>
        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: 12, flexWrap: "wrap" }}>
          <div>
            <div style={{ fontSize: "1.02rem", fontWeight: 800, color: "var(--admin-text)" }}>Payments</div>
            <div style={{ fontSize: ".8rem", color: "var(--admin-muted)", marginTop: 2 }}>Record payments and review current receivables.</div>
          </div>
          <button className="oak-button oak-button--primary" style={{ minHeight: 42, padding: "8px 14px", borderRadius: 10, fontWeight: 700, cursor: "pointer", fontFamily: "inherit", border: "none" }} onClick={() => onOpenPaymentModal()}>
            <i className="ti ti-plus" style={{ marginRight: 6 }} aria-hidden="true" />
            Add Payment
          </button>
        </div>
        {!isLoading && !loadError && <PaymentSummaryCards receivablesData={receivablesData} paymentsData={paymentsData} />}
      </div>

      {isLoading ? (
        <SectionCard title="Loading Payments" subtitle="Fetching receivables and recent payments from Supabase.">
          <FinanceEmptyState message="Loading receivables and payments..." />
        </SectionCard>
      ) : loadError ? (
        <SectionCard
          title="Unable to Load Payments"
          subtitle="The finance data could not be loaded."
          action={(
            <button className="oak-button oak-button--outline" style={{ minHeight: 36, padding: "6px 12px", borderRadius: 10, fontWeight: 700, cursor: "pointer", fontFamily: "inherit" }} onClick={onRetry}>
              Retry
            </button>
          )}
        >
          <FinanceEmptyState message={loadError} />
        </SectionCard>
      ) : (
        <>
          <SectionCard title="Accounts Receivable" subtitle="Outstanding issued invoices and due dates">
            {!receivablesData.some(isOpenReceivable) ? (
              <FinanceEmptyState message="No outstanding invoices." />
            ) : (
              <FinanceTable
                columns={["Customer", "Job / Project", "Invoice Total", "Paid", "Balance Due", "Due Date", "Status", "Days Overdue", "Action"]}
                rows={receivablesData.filter(isOpenReceivable)}
                renderRow={row => {
                  const badge = statusBadge(row.status);
                  const daysOverdue = computeDaysOverdue(row.dueDate, row.balanceDue, row.status);
                  return (
                    <tr key={row.invoiceId} style={{ borderBottom: "1px solid var(--admin-border)" }}>
                      <td style={{ padding: "12px" }}>{row.customer}</td>
                      <td style={{ padding: "12px", color: "var(--admin-muted)" }}>{row.project}</td>
                      <td style={{ padding: "12px" }}>{fmtMoney(row.totalAmount)}</td>
                      <td style={{ padding: "12px" }}>{fmtMoney(row.amountPaid)}</td>
                      <td style={{ padding: "12px", fontWeight: 700 }}>{fmtMoney(row.balanceDue)}</td>
                      <td style={{ padding: "12px" }}>{row.dueDate ? fmtDate(row.dueDate) : "-"}</td>
                      <td style={{ padding: "12px" }}>
                        <span style={{ display: "inline-block", padding: "4px 10px", borderRadius: 999, background: badge.background, color: badge.color, fontSize: ".74rem", fontWeight: 700 }}>{row.status}</span>
                      </td>
                      <td style={{ padding: "12px" }}>{daysOverdue ?? "-"}</td>
                      <td style={{ padding: "12px" }}>
                        <button className="oak-button oak-button--outline" style={{ minHeight: 34, padding: "6px 10px", borderRadius: 10, fontWeight: 700, cursor: "pointer", fontFamily: "inherit" }} onClick={() => onOpenPaymentModal(row.invoiceId)}>
                          Record Payment
                        </button>
                      </td>
                    </tr>
                  );
                }}
              />
            )}
          </SectionCard>

          <SectionCard title="Payment History" subtitle="All-time receipt and reversal entries">
            {paymentsData.length === 0 ? (
              <FinanceEmptyState message="No payments recorded yet." />
            ) : (
              <FinanceTable
                columns={["Date", "Customer / Job", "Payment", "Method", "Reference", "Current Invoice Balance", "Notes", "Status"]}
                rows={paymentsData}
                renderRow={row => (
                  <tr key={row.id} style={{ borderBottom: "1px solid var(--admin-border)" }}>
                    <td style={{ padding: "12px" }}>{fmtDate(row.date)}</td>
                    <td style={{ padding: "12px", fontWeight: 600 }}>{row.customerJob}</td>
                    <td style={{ padding: "12px" }}>{fmtMoney(row.amount)}</td>
                    <td style={{ padding: "12px", color: "var(--admin-muted)" }}>{formatPaymentMethodDisplay(row.method)}</td>
                    <td style={{ padding: "12px", color: "var(--admin-muted)" }}>{row.reference || "-"}</td>
                    <td style={{ padding: "12px" }}>{row.remainingBalance == null ? "-" : fmtMoney(row.remainingBalance)}</td>
                    <td style={{ padding: "12px", color: "var(--admin-muted)" }}>{row.notes || "-"}</td>
                    <td style={{ padding: "12px" }}>{row.reversedAt
                      ? <span>Reversed ({row.reversalReason})</span>
                      : <button className="oak-button oak-button--outline" onClick={() => onReversePayment(row)}>Reverse Entry</button>}</td>
                  </tr>
                )}
              />
            )}
          </SectionCard>
        </>
      )}
    </div>
  );
}

function FinanceReports({
  summary, canViewExpenses, error,
}: {
  summary: FinanceOverviewSummary | null;
  canViewExpenses: boolean;
  error: string | null;
}) {
  return (
    <SectionCard title="All-time finance report" subtitle={canViewExpenses ? "Billed by invoice date, cash by payment date and expenses by expense date." : "Billed by invoice date and cash by payment date."}>
      {summary ? <OverviewKpiGrid summary={summary} canViewExpenses={canViewExpenses} />
        : <FinanceEmptyState message={error || "Loading finance totals..."} />}
    </SectionCard>
  );
}

function FinanceDashboard({
  financeView,
  onFinanceViewChange,
  appRole,
  jobs,
  jobsLoading,
}: {
  financeView: string;
  onFinanceViewChange: (value: string) => void;
  appRole: AppRole | null;
  jobs: FrontendJob[];
  jobsLoading: boolean;
}) {
  const canViewExpenses = canAccessExpenses(appRole);
  const [receivablesState, setReceivablesState] = useState<FinanceReceivableRecord[]>([]);
  const [paymentsState, setPaymentsState] = useState<FinancePaymentRecord[]>([]);
  const [expensesState, setExpensesState] = useState<FinanceExpenseRecord[]>([]);
  const [revenueItemsState, setRevenueItemsState] = useState<FinanceRevenueRecord[]>([]);
  const [overviewSummary, setOverviewSummary] = useState<FinanceOverviewSummary | null>(null);
  const [paymentDraft, setPaymentDraft] = useState<PaymentDraft | null>(null);
  const [reversal, setReversal] = useState<{ payment: FinancePaymentRecord; reason: string } | null>(null);
  const [reversalError, setReversalError] = useState("");
  const [reversalSaving, setReversalSaving] = useState(false);
  const [invoiceJobId, setInvoiceJobId] = useState("");
  const [invoiceDrafts, setInvoiceDrafts] = useState<PreparedInvoiceDraft[]>([]);
  const [invoiceDraftError, setInvoiceDraftError] = useState("");
  const [invoiceDraftSaving, setInvoiceDraftSaving] = useState(false);
  const [expenseDraft, setExpenseDraft] = useState<ExpenseDraft | null>(null);
  const [paymentErrors, setPaymentErrors] = useState<string[]>([]);
  const [expenseErrors, setExpenseErrors] = useState<ExpenseDraftErrors>({});
  const [financeLoading, setFinanceLoading] = useState(true);
  const [financeError, setFinanceError] = useState<string | null>(null);
  const [revenueLoading, setRevenueLoading] = useState(false);
  const [revenueError, setRevenueError] = useState<string | null>(null);
  const [revenueInitialized, setRevenueInitialized] = useState(false);
  const [expensesLoading, setExpensesLoading] = useState(false);
  const [expensesError, setExpensesError] = useState<string | null>(null);
  const [expensesInitialized, setExpensesInitialized] = useState(false);
  const [overviewLoading, setOverviewLoading] = useState(true);
  const [overviewError, setOverviewError] = useState<string | null>(null);
  const [paymentSaving, setPaymentSaving] = useState(false);
  const [expenseSaving, setExpenseSaving] = useState(false);
  const expenseInFlight = useRef(false);
  const expenseRequestIds = useRef(new Map<string, string>());
  const overdueCount = useMemo(
    () => receivablesState.filter(item => isPastDue(item.dueDate, Number(item.balanceDue || 0), item.status)).length,
    [receivablesState]
  );
  const overdueWarningText = useMemo(() => getOverdueWarningText(overdueCount), [overdueCount]);
  const jobsById = useMemo(
    () => new Map(jobs.map((job) => [job.databaseId, job])),
    [jobs]
  );
  const expenseJobOptions = useMemo(
    () => [...jobs]
      .map((job) => ({
        value: job.databaseId,
        label: formatExpenseJobOption(job),
      }))
      .sort((left, right) => left.label.localeCompare(right.label)),
    [jobs]
  );
  const quoteJobs = jobs.filter(job => job.schedule_type === "residential" && job.estimate_database_id);
  const receivableOptions = receivablesState
    .filter(isOpenReceivable)
    .map(item => ({
      key: item.invoiceId,
      customer: item.customer,
      project: item.project,
      invoiceProject: item.invoiceProject,
      label: `${item.customer} - ${item.project} - Balance ${fmtMoney(item.balanceDue)}`,
      ...item,
    }));

  useEffect(() => {
    if (typeof window === "undefined") return;
    window.localStorage.removeItem(LEGACY_FINANCE_PAYMENTS_STORAGE_KEY);
    window.localStorage.removeItem(LEGACY_FINANCE_RECEIVABLES_STORAGE_KEY);
    window.localStorage.removeItem("southernOakFinanceRevenueItems");
  }, []);

  useEffect(() => {
    if (!canViewExpenses) {
      expenseRequestIds.current.clear();
      setExpensesState([]);
      setExpensesInitialized(false);
      setExpenseDraft(null);
      setExpenseErrors({});
      if (financeView === "expenses") {
        onFinanceViewChange("overview");
      }
    }
  }, [canViewExpenses, financeView, onFinanceViewChange]);

  const refreshOverviewSummary = async () => {
    setOverviewLoading(true);
    setOverviewError(null);
    try {
      const summary = await fetchFinanceOverviewSummary(appRole);
      setOverviewSummary(summary);
    } catch (error) {
      setOverviewSummary(null);
      setOverviewError(error instanceof Error ? error.message : "Unable to load finance overview summary.");
    } finally {
      setOverviewLoading(false);
    }
  };

  const refreshPaymentsData = async () => {
    setFinanceLoading(true);
    setFinanceError(null);
    try {
      const snapshot = await fetchFinancePaymentsSnapshot();
      setReceivablesState(snapshot.receivables);
      setPaymentsState(snapshot.payments);
    } catch (error) {
      setFinanceError(error instanceof Error ? error.message : "Unable to load finance data.");
    } finally {
      setFinanceLoading(false);
    }
  };

  const refreshRevenueData = async () => {
    setRevenueInitialized(true);
    setRevenueLoading(true);
    setRevenueError(null);

    try {
      const snapshot = await fetchFinanceRevenueSnapshot();
      setRevenueItemsState(snapshot.items);
    } catch (error) {
      setRevenueItemsState([]);
      setRevenueError(error instanceof Error ? error.message : "Unable to load revenue data.");
    } finally {
      setRevenueLoading(false);
    }
  };

  const refreshExpensesData = async () => {
    if (!canViewExpenses) {
      return;
    }

    setExpensesInitialized(true);
    setExpensesLoading(true);
    setExpensesError(null);

    try {
      const snapshot = await fetchFinanceExpensesSnapshot(appRole);
      setExpensesState(snapshot.expenses);
    } catch (error) {
      setExpensesState([]);
      setExpensesError(error instanceof Error ? error.message : "Unable to load expense data.");
    } finally {
      setExpensesLoading(false);
    }
  };

  useEffect(() => {
    if (!canAccessFinance(appRole)) return;
    void refreshPaymentsData();
    void refreshOverviewSummary();
  }, [appRole]);

  useEffect(() => {
    if (!canViewExpenses || financeView !== "expenses" || expensesInitialized) {
      return;
    }

    void refreshExpensesData();
  }, [canViewExpenses, financeView, expensesInitialized]);

  useEffect(() => {
    if (!canAccessFinance(appRole) || financeView !== "revenue" || revenueInitialized) {
      return;
    }

    void refreshRevenueData();
  }, [appRole, financeView, revenueInitialized]);

  const openPaymentModal = (receivableKey = "") => {
    const selected = receivableOptions.find(item => item.key === receivableKey);
    setPaymentDraft({
      ...getInitialPaymentDraft(receivableKey),
      invoiceProject: selected?.invoiceProject || "",
    });
    setPaymentErrors([]);
  };

  const handlePaymentDraftChange = (field: string, value: string) => {
    setPaymentErrors([]);
    setPaymentDraft((current) => {
      if (!current) return current;
      if (field === "receivableKey") {
        const selected = receivableOptions.find(item => item.key === value);
        return {
          ...current,
          receivableKey: value,
          invoiceProject: selected?.invoiceProject || "",
        };
      }
      return { ...current, [field]: value };
    });
  };

  const openExpenseModal = () => {
    expenseRequestIds.current.clear();
    setExpenseDraft(getInitialExpenseDraft());
    setExpenseErrors({});
  };

  const handleExpenseDraftChange = (field: keyof ExpenseDraft, value: string) => {
    setExpenseErrors((current) => ({
      ...current,
      [field]: field === "amount" ? getExpenseAmountError(value) : "",
      general: "",
    }));
    setExpenseDraft((current) => current ? { ...current, [field]: value } : current);
  };

  const savePayment = async () => {
    if (!paymentDraft || paymentSaving) return;
    const errors: string[] = [];
    const selected = receivableOptions.find(item => item.key === paymentDraft.receivableKey);
    const amount = Number(paymentDraft.amount);
    if (!selected) errors.push("Select a customer/job.");
    if (!paymentDraft.amount) errors.push("Enter a payment amount.");
    if (paymentDraft.amount && !isValidMoneyAmount(paymentDraft.amount)) errors.push("Enter a positive amount with up to two decimal places.");
    if (!isValidDateInput(paymentDraft.date)) errors.push("Enter a valid payment date.");
    if (errors.length > 0) {
      setPaymentErrors(errors);
      return;
    }
    if (!selected) return;

    setPaymentSaving(true);

    try {
      await createPayment({
        requestId: paymentDraft.requestId,
        invoiceId: selected.invoiceId,
        paymentDate: paymentDraft.date,
        amount,
        paymentMethod: paymentDraft.method,
        referenceNumber: paymentDraft.reference,
        notes: paymentDraft.notes,
      });
      await Promise.all([
        refreshPaymentsData(),
        refreshRevenueData(),
        refreshOverviewSummary(),
      ]);
      setPaymentDraft(null);
      setPaymentErrors([]);
    } catch (error) {
      setPaymentErrors([error instanceof Error ? error.message : "Unable to save payment."]);
    } finally {
      setPaymentSaving(false);
    }
  };

  const saveReversal = async () => {
    if (!reversal || reversalSaving || !reversal.reason.trim()) return;
    setReversalSaving(true);
    setReversalError("");
    try {
      await reversePayment(reversal.payment.id, reversal.reason);
      setReversal(null);
      await Promise.all([refreshPaymentsData(), refreshRevenueData(), refreshOverviewSummary()]);
    } catch (error) {
      setReversalError(error instanceof Error ? error.message : "Unable to reverse payment.");
    } finally {
      setReversalSaving(false);
    }
  };

  const saveInvoiceDrafts = async () => {
    if (!invoiceJobId || invoiceDraftSaving) return;
    setInvoiceDraftSaving(true);
    setInvoiceDraftError("");
    setInvoiceDrafts([]);
    try {
      setInvoiceDrafts(await prepareInvoiceDrafts(invoiceJobId));
      await refreshRevenueData();
    } catch (error) {
      setInvoiceDraftError(error instanceof Error ? error.message : "Unable to prepare invoice drafts.");
    } finally {
      setInvoiceDraftSaving(false);
    }
  };

  const saveExpense = async () => {
    if (!expenseDraft || expenseInFlight.current) return;

    const nextErrors: ExpenseDraftErrors = {};
    const amountError = getExpenseAmountError(expenseDraft.amount);

    if (!isValidDateInput(expenseDraft.expenseDate)) {
      nextErrors.expenseDate = "Enter a valid expense date.";
    }

    if (!expenseDraft.category || !EXPENSE_CATEGORY_VALUES.includes(expenseDraft.category as ExpenseCategory)) {
      nextErrors.category = "Select a valid expense category.";
    }

    if (!expenseDraft.description.trim()) {
      nextErrors.description = "Enter an expense description.";
    }

    if (amountError) {
      nextErrors.amount = amountError;
    }

    if (Object.keys(nextErrors).length > 0) {
      setExpenseErrors(nextErrors);
      return;
    }

    const amount = Number(expenseDraft.amount.trim());

    const payload: Omit<CreateExpenseInput, "requestId"> = {
      jobId: expenseDraft.jobId || null,
      expenseDate: expenseDraft.expenseDate,
      category: expenseDraft.category as ExpenseCategory,
      vendor: expenseDraft.vendor.trim(),
      description: expenseDraft.description.trim(),
      amount,
      paymentMethod: expenseDraft.paymentMethod.trim(),
      receiptUrl: expenseDraft.receiptUrl.trim(),
      notes: expenseDraft.notes.trim(),
    };
    const intent = JSON.stringify(payload);
    const requestId = expenseRequestIds.current.get(intent) ?? crypto.randomUUID();
    expenseRequestIds.current.set(intent, requestId);

    expenseInFlight.current = true;
    setExpenseSaving(true);

    try {
      await createExpense(appRole, { ...payload, requestId });
      expenseRequestIds.current.clear();
      setExpenseDraft(null);
      setExpenseErrors({});
      await Promise.all([
        refreshExpensesData(),
        refreshOverviewSummary(),
      ]);
    } catch (error) {
      setExpenseErrors({
        general: `${error instanceof Error ? error.message : "Unable to save expense."} Retry with the same details or check recorded expenses before entering it again.`,
      });
    } finally {
      expenseInFlight.current = false;
      setExpenseSaving(false);
    }
  };

  if (!canAccessFinance(appRole)) return null;

  return (
    <div style={{ display: "flex", flexDirection: "column", gap: 18 }}>
      <FinanceHeaderCard financeView={financeView} overdueWarningText={overdueWarningText} canViewExpenses={canViewExpenses} onFinanceViewChange={onFinanceViewChange} />

      {financeView === "overview" && (
        <>
          {overviewLoading ? (
            <SectionCard title="Loading Overview" subtitle="Fetching live finance totals from Supabase.">
              <FinanceEmptyState message="Loading finance totals..." />
            </SectionCard>
          ) : overviewError ? (
            <SectionCard
              title="Unable to Load Overview"
              subtitle="The live finance summary could not be loaded."
              action={(
                <button className="oak-button oak-button--outline" style={{ minHeight: 36, padding: "6px 12px", borderRadius: 10, fontWeight: 700, cursor: "pointer", fontFamily: "inherit" }} onClick={() => { void refreshOverviewSummary(); }}>
                  Retry
                </button>
              )}
            >
              <FinanceEmptyState message={overviewError} />
            </SectionCard>
          ) : hasOverviewSummaryData(overviewSummary) ? (
            <OverviewKpiGrid summary={overviewSummary as FinanceOverviewSummary} canViewExpenses={canViewExpenses} />
          ) : (
            <SectionCard title="Overview Totals" subtitle="All-time finance totals from Supabase.">
              <FinanceEmptyState message={canViewExpenses ? "No collected payments, open receivables, or recorded expenses found yet." : "No collected payments or open receivables found yet."} />
            </SectionCard>
          )}
        </>
      )}

      {financeView === "revenue" && (
        <>
          <SectionCard title="Prepare Invoice Drafts" subtitle="Use the accepted residential quote and its recorded deposit terms. Issuance and financial closeout are pending approval.">
            <label style={labelStyle} htmlFor="invoice-draft-job">Residential job</label>
            <select className="finance-select" id="invoice-draft-job" value={invoiceJobId} disabled={invoiceDraftSaving}
              onChange={event => { setInvoiceJobId(event.target.value); setInvoiceDrafts([]); setInvoiceDraftError(""); }}>
              <option value="">{jobsLoading ? "Loading jobs..." : "Select a quote-linked job"}</option>
              {quoteJobs.map(job => <option key={job.databaseId} value={job.databaseId}>{formatExpenseJobOption(job)}</option>)}
            </select>
            <button className="oak-button oak-button--primary" disabled={!invoiceJobId || invoiceDraftSaving}
              onClick={() => void saveInvoiceDrafts()}>{invoiceDraftSaving ? "Preparing..." : "Prepare Drafts"}</button>
            {invoiceDraftError && <p role="alert">{invoiceDraftError}</p>}
            {invoiceDrafts.length > 0 && <ul aria-label="Prepared drafts">
              {invoiceDrafts.map(draft => <li key={draft.invoice_id}>{draft.reference} ({draft.allocation}) {fmtMoney(draft.amount)}</li>)}
            </ul>}
          </SectionCard>
          {!overviewLoading && overviewSummary && <OverviewKpiGrid summary={overviewSummary} canViewExpenses={false} />}
          <RevenueView
          revenueItems={revenueItemsState}
          jobsById={jobsById}
          jobsLoading={jobsLoading}
          isLoading={revenueLoading}
          loadError={revenueError}
          onRetry={() => {
            void refreshRevenueData();
          }}
          />
        </>
      )}
      {financeView === "payments" && (
        <PaymentsView
          receivablesData={receivablesState}
          paymentsData={paymentsState}
          isLoading={financeLoading}
          loadError={financeError}
          onRetry={() => {
            void refreshPaymentsData();
          }}
          onOpenPaymentModal={openPaymentModal}
          onReversePayment={payment => { setReversal({ payment, reason: "" }); setReversalError(""); }}
        />
      )}
      {financeView === "expenses" && canViewExpenses && (
        <ExpensesView
          expenses={expensesState}
          jobsById={jobsById}
          jobsLoading={jobsLoading}
          isLoading={expensesLoading}
          loadError={expensesError}
          onRetry={() => {
            void refreshExpensesData();
          }}
          onOpenExpenseModal={openExpenseModal}
        />
      )}
      {financeView === "reports" && <FinanceReports summary={overviewLoading ? null : overviewSummary} canViewExpenses={canViewExpenses} error={overviewError} />}
      {reversal && (
        <div className="finance-modal-overlay">
          <div className="finance-modal-shell" role="dialog" aria-modal="true" aria-label="Reverse payment entry">
            <div className="finance-modal-header">
              <div>
                <div className="finance-modal-title">Reverse payment entry</div>
                <div className="finance-modal-subtitle">{fmtMoney(reversal.payment.amount)} for {reversal.payment.customerJob}. This corrects the ledger entry only.</div>
              </div>
            </div>
            <div className="finance-modal-body">
              <label style={labelStyle} htmlFor="payment-reversal-reason">Reason</label>
              <textarea id="payment-reversal-reason" className="finance-payment-textarea" maxLength={500}
                value={reversal.reason} disabled={reversalSaving}
                onChange={event => setReversal({ ...reversal, reason: event.target.value })} />
              {reversalError && <p role="alert">{reversalError}</p>}
              <div className="finance-modal-actions">
                <button className="oak-button oak-button--outline" disabled={reversalSaving} onClick={() => setReversal(null)}>Cancel</button>
                <button className="oak-button oak-button--primary" disabled={!reversal.reason.trim() || reversalSaving}
                  onClick={() => void saveReversal()}>Confirm Reversal</button>
              </div>
            </div>
          </div>
        </div>
      )}
      {paymentDraft && (
        <AddPaymentModal
          receivableOptions={receivableOptions}
          draft={paymentDraft}
          errors={paymentErrors}
          saving={paymentSaving}
          onChange={handlePaymentDraftChange}
          onClose={() => {
            if (paymentSaving) return;
            setPaymentDraft(null);
            setPaymentErrors([]);
          }}
          onSave={() => {
            if (paymentSaving) return;
            void savePayment();
          }}
        />
      )}
      {expenseDraft && canViewExpenses && (
        <AddExpenseModal
          draft={expenseDraft}
          errors={expenseErrors}
          jobOptions={expenseJobOptions}
          jobsLoading={jobsLoading}
          onChange={handleExpenseDraftChange}
          onClose={() => {
            if (expenseInFlight.current) return;
            expenseRequestIds.current.clear();
            setExpenseDraft(null);
            setExpenseErrors({});
          }}
          onSave={() => {
            if (expenseSaving) return;
            void saveExpense();
          }}
        />
      )}
    </div>
  );
}

export default FinanceDashboard;
