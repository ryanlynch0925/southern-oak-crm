import { canAccessExpenses, canAccessFinance, type AppRole } from "../auth/roles";
import { supabase } from "../../../lib/supabase";

interface SupabaseErrorSummary {
  message?: string;
  code?: string;
  details?: string;
  hint?: string;
}

export interface FinanceRevenueSourceRow {
  invoice_id: string;
  customer_id: string;
  job_id: string | null;
  invoice_number: string | null;
  invoice_date: string;
  due_date: string | null;
  total_amount: number | string;
  status: string | null;
  amount_paid: number | string;
  balance_due: number | string;
}

interface PaymentRow {
  id: string;
  invoice_id: string;
  payment_date: string;
  amount: number | string;
  payment_method: string | null;
  reference_number: string | null;
  notes: string | null;
  created_at: string;
  reversed_at: string | null;
  reversal_reason: string | null;
}

interface ExpenseRow {
  id: string;
  job_id: string | null;
  expense_date: string;
  category: string | null;
  vendor: string | null;
  description: string | null;
  amount: number | string;
  payment_method: string | null;
  receipt_url: string | null;
  notes: string | null;
  created_at: string;
  updated_at: string;
}

interface FinanceOverviewSummaryRow {
  total_revenue: number | string | null;
  unpaid_balance: number | string | null;
  total_expenses?: number | string | null;
  net_profit?: number | string | null;
  billed_total: number | string;
}

interface CustomerLookupRow {
  id: string;
  first_name: string | null;
  last_name: string | null;
  company_name: string | null;
}

interface JobLookupRow {
  id: string;
  job_name: string | null;
}

export const EXPENSE_CATEGORY_VALUES = [
  "material",
  "labor",
  "fuel",
  "equipment",
  "subcontractor",
  "dump_fee",
  "office",
  "software",
  "insurance",
  "general",
  "other",
] as const;

export type ExpenseCategory = typeof EXPENSE_CATEGORY_VALUES[number];

export interface FinanceReceivableRecord {
  invoiceId: string;
  customerId: string;
  jobId: string | null;
  invoiceNumber: string;
  invoiceDate: string;
  dueDate: string | null;
  totalAmount: number;
  amountPaid: number;
  balanceDue: number;
  status: string;
  customer: string;
  project: string;
  invoiceProject: string;
}

export interface FinanceRevenueRecord {
  invoiceId: string;
  customerId: string;
  jobId: string | null;
  invoiceNumber: string;
  invoiceDate: string;
  dueDate: string | null;
  totalAmount: number;
  amountPaid: number;
  balanceDue: number;
  rawStatus: string | null;
  statusLabel: string;
  customerName: string;
}

export interface FinancePaymentRecord {
  id: string;
  invoiceId: string;
  date: string;
  amount: number;
  method: string;
  reference: string;
  notes: string;
  createdAt: string;
  customerJob: string;
  remainingBalance: number | null;
  reversedAt: string | null;
  reversalReason: string | null;
}

export interface FinanceExpenseRecord {
  id: string;
  jobId: string | null;
  expenseDate: string;
  category: ExpenseCategory;
  vendor: string;
  description: string;
  amount: number;
  paymentMethod: string;
  receiptUrl: string;
  notes: string;
  createdAt: string;
  updatedAt: string;
}

export interface FinancePaymentsSnapshot {
  receivables: FinanceReceivableRecord[];
  payments: FinancePaymentRecord[];
}

export interface FinanceRevenueSnapshot {
  items: FinanceRevenueRecord[];
}

export interface FinanceExpensesSnapshot {
  expenses: FinanceExpenseRecord[];
}

export interface FinanceOverviewSummary {
  totalRevenue: number;
  unpaidBalance: number;
  totalExpenses: number | null;
  cashLessExpenses: number | null;
  billedTotal: number;
}

export interface CreatePaymentInput {
  requestId: string;
  invoiceId: string;
  paymentDate: string;
  amount: number;
  paymentMethod: string;
  referenceNumber?: string;
  notes?: string;
}

export interface CreateExpenseInput {
  requestId: string;
  jobId?: string | null;
  expenseDate: string;
  category: ExpenseCategory;
  vendor?: string;
  description: string;
  amount: number;
  paymentMethod?: string;
  receiptUrl?: string;
  notes?: string;
}

export class FinanceServiceError extends Error {
  supabaseError: SupabaseErrorSummary;

  constructor(context: string, error: unknown) {
    const supabaseError = summarizeSupabaseError(error);
    super(`${context}: ${supabaseError.message || "Supabase request failed."}`);
    this.name = "FinanceServiceError";
    this.supabaseError = supabaseError;
  }
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

function summarizeSupabaseError(error: unknown): SupabaseErrorSummary {
  if (!isRecord(error)) {
    return {};
  }

  return {
    message: typeof error.message === "string" ? error.message : undefined,
    code: typeof error.code === "string" ? error.code : undefined,
    details: typeof error.details === "string" ? error.details : undefined,
    hint: typeof error.hint === "string" ? error.hint : undefined,
  };
}

function throwFinanceServiceError(context: string, error: unknown): never {
  const serviceError = new FinanceServiceError(context, error);

  console.error(context, {
    message: serviceError.supabaseError.message,
    code: serviceError.supabaseError.code,
    details: serviceError.supabaseError.details,
    hint: serviceError.supabaseError.hint,
  });

  throw serviceError;
}

function toMoney(value: number | string | null | undefined) {
  const numeric = Number(value ?? 0);
  if (!Number.isFinite(numeric)) throw new Error("A finance record has an invalid amount. Review the source data.");
  return numeric;
}

function toStatusLabel(value: string | null | undefined) {
  return String(value || "unknown")
    .split("_")
    .filter(Boolean)
    .map((part) => part.charAt(0).toUpperCase() + part.slice(1))
    .join(" ");
}

function getTodayIsoDate() {
  return new Date().toISOString().slice(0, 10);
}

function toInvoiceNumber(value: string | null | undefined) {
  return value?.trim() || "Invoice";
}

function resolveInvoiceStatusLabel(row: Pick<FinanceRevenueSourceRow, "status" | "amount_paid" | "balance_due" | "due_date">) {
  if (row.status?.trim()) {
    return toStatusLabel(row.status);
  }

  const amountPaid = toMoney(row.amount_paid);
  const balanceDue = toMoney(row.balance_due);

  if (balanceDue <= 0) {
    return "Paid";
  }

  if (amountPaid > 0) {
    return "Partial";
  }

  if (row.due_date && row.due_date < getTodayIsoDate()) {
    return "Overdue";
  }

  return "Unpaid";
}

function isExpenseCategory(value: string | null | undefined): value is ExpenseCategory {
  return EXPENSE_CATEGORY_VALUES.includes(String(value || "") as ExpenseCategory);
}

function toExpenseCategory(value: string | null | undefined): ExpenseCategory {
  return isExpenseCategory(value) ? value : "other";
}

function formatCustomerName(customer: CustomerLookupRow | null | undefined) {
  if (!customer) {
    return "Unknown Customer";
  }

  const fullName = [customer.first_name, customer.last_name]
    .map((part) => part?.trim())
    .filter(Boolean)
    .join(" ");

  return customer.company_name?.trim() || fullName || "Unknown Customer";
}

async function fetchFinanceLookup<Row extends { id: string }>(table: string, columns: string, ids: string[]) {
  const rows = new Map<string, Row>();
  for (let offset = 0; offset < ids.length; offset += 100) {
    const { data, error } = await supabase.from(table).select(columns).in("id", ids.slice(offset, offset + 100));
    if (error) throwFinanceServiceError(`Unable to load finance ${table}`, error);
    for (const row of (data || []) as unknown as Row[]) rows.set(row.id, row);
  }
  return rows;
}

function fetchCustomerLookup(customerIds: string[]) {
  return fetchFinanceLookup<CustomerLookupRow>("customers", "id, first_name, last_name, company_name", customerIds);
}

function fetchJobLookup(jobIds: string[]) {
  return fetchFinanceLookup<JobLookupRow>("jobs", "id, job_name", jobIds);
}

async function readFinancePages<Row>(
  fetchPage: (from: number, to: number) => PromiseLike<{ data: unknown; error: unknown }>,
  context: string
) {
  const rows: Row[] = [];
  const pageSize = 250;
  for (let offset = 0; ; offset += pageSize) {
    const { data, error } = await fetchPage(offset, offset + pageSize - 1);
    if (error) throwFinanceServiceError(context, error);
    const page = (data || []) as Row[];
    rows.push(...page);
    if (page.length < pageSize) return rows;
  }
}

function fetchInvoiceSummaryRows(orderMode: "receivables" | "revenue") {
  return readFinancePages<FinanceRevenueSourceRow>((from, to) => {
    let query = supabase.from("invoice_payment_summary")
      .select("invoice_id, customer_id, job_id, invoice_number, invoice_date, due_date, total_amount, status, amount_paid, balance_due");
    if (orderMode === "receivables") query = query.order("due_date", { ascending: true });
    return query.order("invoice_date", { ascending: false }).order("invoice_id").range(from, to);
  }, orderMode === "revenue" ? "Unable to load revenue invoices" : "Unable to load receivables");
}

function fetchPaymentRows() {
  return readFinancePages<PaymentRow>((from, to) => supabase.from("payments")
    .select("id, invoice_id, payment_date, amount, payment_method, reference_number, notes, created_at, reversed_at, reversal_reason")
    .order("payment_date", { ascending: false }).order("created_at", { ascending: false })
    .order("id").range(from, to), "Unable to load payments");
}

function fetchExpenseRows() {
  return readFinancePages<ExpenseRow>((from, to) => supabase.from("expenses")
    .select("id, job_id, expense_date, category, vendor, description, amount, payment_method, receipt_url, notes, created_at, updated_at")
    .order("expense_date", { ascending: false }).order("created_at", { ascending: false })
    .order("id").range(from, to), "Unable to load expenses");
}

export async function fetchFinanceOverviewSummary(role: AppRole | null): Promise<FinanceOverviewSummary> {
  if (!canAccessFinance(role)) throw new Error("Finance access denied.");
  const includeExpenses = canAccessExpenses(role);
  const summary = supabase.from("finance_dashboard_summary");
  const { data, error } = includeExpenses
    ? await summary.select("total_revenue, unpaid_balance, billed_total, total_expenses, net_profit").maybeSingle()
    : await summary.select("total_revenue, unpaid_balance, billed_total").maybeSingle();

  if (error) {
    throwFinanceServiceError("Unable to load finance overview summary", error);
  }

  if (!data) throw new Error("Finance totals are unavailable.");
  const row = data as FinanceOverviewSummaryRow;

  return {
    totalRevenue: toMoney(row?.total_revenue),
    unpaidBalance: toMoney(row?.unpaid_balance),
    totalExpenses: includeExpenses && row?.total_expenses != null ? toMoney(row.total_expenses) : null,
    cashLessExpenses: includeExpenses && row.net_profit != null ? toMoney(row.net_profit) : null,
    billedTotal: toMoney(row.billed_total),
  };
}

function mapReceivables(
  summaryRows: FinanceRevenueSourceRow[],
  customerLookup: Map<string, CustomerLookupRow>,
  jobLookup: Map<string, JobLookupRow>
) {
  return summaryRows.map((row) => {
    const customerName = formatCustomerName(customerLookup.get(row.customer_id));
    const jobName = row.job_id ? jobLookup.get(row.job_id)?.job_name?.trim() || "" : "";
    const invoiceNumber = toInvoiceNumber(row.invoice_number);
    const project = jobName || invoiceNumber;
    const invoiceProject = [invoiceNumber, jobName].filter(Boolean).join(" - ") || invoiceNumber;

    return {
      invoiceId: row.invoice_id,
      customerId: row.customer_id,
      jobId: row.job_id,
      invoiceNumber,
      invoiceDate: row.invoice_date,
      dueDate: row.due_date,
      totalAmount: toMoney(row.total_amount),
      amountPaid: toMoney(row.amount_paid),
      balanceDue: toMoney(row.balance_due),
      status: resolveInvoiceStatusLabel(row),
      customer: customerName,
      project,
      invoiceProject,
    } satisfies FinanceReceivableRecord;
  });
}

function mapRevenueItems(
  summaryRows: FinanceRevenueSourceRow[],
  customerLookup: Map<string, CustomerLookupRow>
) {
  return summaryRows.map((row) => ({
    invoiceId: row.invoice_id,
    customerId: row.customer_id,
    jobId: row.job_id,
    invoiceNumber: toInvoiceNumber(row.invoice_number),
    invoiceDate: row.invoice_date,
    dueDate: row.due_date,
    totalAmount: toMoney(row.total_amount),
    amountPaid: toMoney(row.amount_paid),
    balanceDue: toMoney(row.balance_due),
    rawStatus: row.status,
    statusLabel: resolveInvoiceStatusLabel(row),
    customerName: formatCustomerName(customerLookup.get(row.customer_id)),
  } satisfies FinanceRevenueRecord));
}

function mapPayments(
  paymentRows: PaymentRow[],
  receivables: FinanceReceivableRecord[]
) {
  const receivableByInvoiceId = new Map(receivables.map((row) => [row.invoiceId, row]));
  return paymentRows.map((row) => {
    const receivable = receivableByInvoiceId.get(row.invoice_id);
    const customerJob = receivable
      ? `${receivable.customer} - ${receivable.project}`
      : `Invoice ${row.invoice_id.slice(0, 8).toUpperCase()}`;

    return {
      id: row.id,
      invoiceId: row.invoice_id,
      date: row.payment_date,
      amount: toMoney(row.amount),
      method: row.payment_method?.trim() || "-",
      reference: row.reference_number?.trim() || "",
      notes: row.notes?.trim() || "",
      createdAt: row.created_at,
      customerJob,
      remainingBalance: receivable?.balanceDue ?? null,
      reversedAt: row.reversed_at,
      reversalReason: row.reversal_reason,
    } satisfies FinancePaymentRecord;
  });
}

function mapExpenses(expenseRows: ExpenseRow[]) {
  return expenseRows.map((row) => ({
    id: row.id,
    jobId: row.job_id,
    expenseDate: row.expense_date,
    category: toExpenseCategory(row.category),
    vendor: row.vendor?.trim() || "",
    description: row.description?.trim() || "",
    amount: toMoney(row.amount),
    paymentMethod: row.payment_method?.trim() || "",
    receiptUrl: row.receipt_url?.trim() || "",
    notes: row.notes?.trim() || "",
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  } satisfies FinanceExpenseRecord));
}

export async function fetchFinancePaymentsSnapshot(): Promise<FinancePaymentsSnapshot> {
  const summaryRows = await fetchInvoiceSummaryRows("receivables");

  const customerIds = [...new Set(summaryRows.map((row) => row.customer_id).filter(Boolean))];
  const jobIds = [...new Set(summaryRows.map((row) => row.job_id).filter((value): value is string => !!value))];

  const [customerLookup, jobLookup, paymentRows] = await Promise.all([
    fetchCustomerLookup(customerIds),
    fetchJobLookup(jobIds),
    fetchPaymentRows(),
  ]);

  const receivables = mapReceivables(summaryRows, customerLookup, jobLookup);
  const payments = mapPayments(paymentRows, receivables);

  return { receivables, payments };
}

export async function fetchFinanceRevenueSnapshot(): Promise<FinanceRevenueSnapshot> {
  const summaryRows = await fetchInvoiceSummaryRows("revenue");
  const customerIds = [...new Set(summaryRows.map((row) => row.customer_id).filter(Boolean))];
  const customerLookup = await fetchCustomerLookup(customerIds);

  return {
    items: mapRevenueItems(summaryRows, customerLookup),
  };
}

export async function fetchFinanceExpensesSnapshot(role: AppRole | null): Promise<FinanceExpensesSnapshot> {
  if (!canAccessExpenses(role)) throw new Error("Expense access denied.");
  const expenseRows = await fetchExpenseRows();
  return {
    expenses: mapExpenses(expenseRows),
  };
}

export interface PreparedInvoiceDraft {
  invoice_id: string;
  reference: string;
  allocation: "full" | "deposit" | "balance";
  amount: number;
}

export async function prepareInvoiceDrafts(jobId: string): Promise<PreparedInvoiceDraft[]> {
  const { data, error } = await supabase.rpc("prepare_quote_invoice_drafts", { job_key: jobId });
  if (error) throwFinanceServiceError("Unable to prepare invoice drafts", error);
  if (!data?.length) throw new Error("No invoice drafts were returned.");
  return data;
}

export async function createPayment(input: CreatePaymentInput) {
  const { error } = await supabase.rpc("record_invoice_receipt", {
    invoice_key: input.invoiceId,
    receipt_key: input.requestId,
    received_on: input.paymentDate,
    receipt_amount: input.amount,
    method: input.paymentMethod || null,
    receipt_reference: input.referenceNumber?.trim() || null,
    receipt_notes: input.notes?.trim() || null,
  });
  if (error) throwFinanceServiceError("Unable to save payment", error);
}

export async function reversePayment(paymentId: string, reason: string) {
  const { error } = await supabase.rpc("reverse_invoice_receipt", {
    payment_key: paymentId,
    reason: reason.trim(),
  });
  if (error) throwFinanceServiceError("Unable to reverse payment entry", error);
}

export async function createExpense(role: AppRole | null, input: CreateExpenseInput) {
  if (!canAccessExpenses(role)) throw new Error("Expense access denied.");
  const { data, error } = await supabase.rpc("record_business_expense", { payload: {
    request_id: input.requestId,
    job_id: input.jobId || null,
    expense_date: input.expenseDate,
    category: input.category,
    vendor: input.vendor,
    description: input.description,
    amount: input.amount,
    payment_method: input.paymentMethod,
    receipt_url: input.receiptUrl,
    notes: input.notes,
  }});
  if (error) throwFinanceServiceError("Unable to save expense", error);
  if (typeof data !== "string" || !/^[0-9a-f-]{36}$/i.test(data)) {
    throw new Error("Expense confirmation was unavailable.");
  }
}
