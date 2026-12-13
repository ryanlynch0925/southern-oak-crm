import { canManagePricing, type AppRole } from "../auth/roles";
import { supabase } from "../../../lib/supabase";
import type {
  CalculateEstimatePricingInput,
  EstimatePaymentMethod,
  OfficePricingResult,
  EstimateCalculation,
  EstimateCalculationJson,
  EstimateCalculationJsonObject,
  EstimateCalculationLineItem,
  EstimateCalculationWarning,
  EstimateCalculationWithLineItems,
  EstimateCustomerSummaryLineInput,
  ManualEstimateCostLineInput,
} from "./estimateCalculationTypes";

type EstimateCalculationServiceErrorCode =
  | "FORBIDDEN"
  | "NOT_FOUND"
  | "VALIDATION"
  | "UNKNOWN";

const ESTIMATE_CALCULATION_SELECT = `
  id,
  estimate_id,
  calculation_version,
  rate_set_id,
  status,
  pricing_mode,
  payment_method,
  target_margin_pct,
  processing_fee_pct,
  contingency_pct,
  overhead_pct,
  direct_cost_subtotal,
  contingency_amount,
  overhead_amount,
  total_estimated_cost,
  exact_selling_price,
  minimum_charge,
  minimum_applied,
  rounded_customer_price,
  override_customer_price,
  override_reason,
  final_customer_price,
  gross_profit_amount,
  gross_margin_pct,
  completeness_status,
  missing_inputs,
  input_snapshot,
  calculation_snapshot,
  approved_at,
  approved_by,
  created_at,
  updated_at,
  created_by,
  updated_by
`;

const ESTIMATE_CALCULATION_WITH_LINES_SELECT = `
  id,
  estimate_id,
  calculation_version,
  rate_set_id,
  status,
  pricing_mode,
  payment_method,
  target_margin_pct,
  processing_fee_pct,
  contingency_pct,
  overhead_pct,
  direct_cost_subtotal,
  contingency_amount,
  overhead_amount,
  total_estimated_cost,
  exact_selling_price,
  minimum_charge,
  minimum_applied,
  rounded_customer_price,
  override_customer_price,
  override_reason,
  final_customer_price,
  gross_profit_amount,
  gross_margin_pct,
  completeness_status,
  missing_inputs,
  input_snapshot,
  calculation_snapshot,
  approved_at,
  approved_by,
  created_at,
  updated_at,
  created_by,
  updated_by,
  line_items:estimate_calculation_line_items (
    id,
    calculation_id,
    sort_order,
    line_key,
    label,
    cost_category,
    source_type,
    quantity,
    unit,
    cost_rate,
    extended_cost,
    rate_item_id,
    notes,
    metadata,
    created_at
  )
`;

const ESTIMATE_CALCULATION_ERROR_PREFIXES: Record<string, EstimateCalculationServiceErrorCode> = {
  ESTIMATE_CALCULATION_FORBIDDEN: "FORBIDDEN",
  ESTIMATE_CALCULATION_NOT_FOUND: "NOT_FOUND",
  ESTIMATE_CALCULATION_VALIDATION: "VALIDATION",
};

interface DatabaseEstimateCalculationRecord {
  id: unknown;
  estimate_id: unknown;
  calculation_version: unknown;
  rate_set_id: unknown;
  status: unknown;
  pricing_mode: unknown;
  payment_method: unknown;
  target_margin_pct: unknown;
  processing_fee_pct: unknown;
  contingency_pct: unknown;
  overhead_pct: unknown;
  direct_cost_subtotal: unknown;
  contingency_amount: unknown;
  overhead_amount: unknown;
  total_estimated_cost: unknown;
  exact_selling_price: unknown;
  minimum_charge: unknown;
  minimum_applied: unknown;
  rounded_customer_price: unknown;
  override_customer_price: unknown;
  override_reason: unknown;
  final_customer_price: unknown;
  gross_profit_amount: unknown;
  gross_margin_pct: unknown;
  completeness_status: unknown;
  missing_inputs: unknown;
  input_snapshot: unknown;
  calculation_snapshot: unknown;
  approved_at: unknown;
  approved_by: unknown;
  created_at: unknown;
  updated_at: unknown;
  created_by: unknown;
  updated_by: unknown;
}

interface DatabaseEstimateCalculationLineItemRecord {
  id: unknown;
  calculation_id: unknown;
  sort_order: unknown;
  line_key: unknown;
  label: unknown;
  cost_category: unknown;
  source_type: unknown;
  quantity: unknown;
  unit: unknown;
  cost_rate: unknown;
  extended_cost: unknown;
  rate_item_id: unknown;
  notes: unknown;
  metadata: unknown;
  created_at: unknown;
}

interface DatabaseEstimateCalculationWithLineItemsRecord extends DatabaseEstimateCalculationRecord {
  line_items?: DatabaseEstimateCalculationLineItemRecord[] | null;
}

export class EstimateCalculationServiceError extends Error {
  code: EstimateCalculationServiceErrorCode;

  constructor(message: string, code: EstimateCalculationServiceErrorCode = "UNKNOWN") {
    super(message);
    this.name = "EstimateCalculationServiceError";
    this.code = code;
  }
}

function requirePricingAccess(role: AppRole | null) {
  if (!canManagePricing(role)) {
    throw new EstimateCalculationServiceError("Pricing access denied.", "FORBIDDEN");
  }
}

function getErrorMessage(error: unknown) {
  if (error instanceof Error) {
    return error.message;
  }

  if (typeof error === "string") {
    return error;
  }

  if (
    typeof error === "object"
    && error !== null
    && "message" in error
    && typeof error.message === "string"
  ) {
    return error.message;
  }

  return "Estimate calculation request failed.";
}

function unwrapRpcError(error: unknown) {
  const message = getErrorMessage(error);

  for (const [prefix, code] of Object.entries(ESTIMATE_CALCULATION_ERROR_PREFIXES)) {
    const marker = `${prefix}:`;
    const markerIndex = message.indexOf(marker);

    if (markerIndex >= 0) {
      const detail = message.slice(markerIndex + marker.length);
      return new EstimateCalculationServiceError(
        detail.trim() || message.trim() || "Estimate calculation request failed.",
        code
      );
    }
  }

  return new EstimateCalculationServiceError(message);
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isCalculation(value: unknown): value is DatabaseEstimateCalculationRecord {
  return isRecord(value) && typeof value.id === "string" && typeof value.estimate_id === "string"
    && typeof value.final_customer_price === "number" && isRecord(value.input_snapshot);
}

function readString(value: unknown) {
  return typeof value === "string" ? value : "";
}

function readNullableString(value: unknown) {
  return typeof value === "string" && value.trim() ? value : null;
}

function readNumber(value: unknown) {
  const numeric = Number(value);
  return Number.isFinite(numeric) ? numeric : 0;
}

function readNullableNumber(value: unknown) {
  if (value == null || value === "") {
    return null;
  }

  const numeric = Number(value);
  return Number.isFinite(numeric) ? numeric : null;
}

function readBoolean(value: unknown) {
  return value === true;
}

function toJsonValue(value: unknown): EstimateCalculationJson {
  if (
    value == null
    || typeof value === "string"
    || typeof value === "number"
    || typeof value === "boolean"
  ) {
    return value as EstimateCalculationJson;
  }

  if (Array.isArray(value)) {
    return value.map((item) => toJsonValue(item));
  }

  if (isRecord(value)) {
    const nextValue: EstimateCalculationJsonObject = {};

    Object.entries(value).forEach(([key, item]) => {
      nextValue[key] = toJsonValue(item);
    });

    return nextValue;
  }

  return null;
}

function normalizeJsonObject(value: unknown): EstimateCalculationJsonObject {
  if (!isRecord(value)) {
    return {};
  }

  const normalizedValue: EstimateCalculationJsonObject = {};

  Object.entries(value).forEach(([key, item]) => {
    normalizedValue[key] = toJsonValue(item);
  });

  return normalizedValue;
}

function normalizeWarnings(value: unknown): EstimateCalculationWarning[] {
  if (!Array.isArray(value)) {
    return [];
  }

  return value
    .map((item) => {
      if (!isRecord(item)) {
        return null;
      }

      const key = readString(item.key);
      const message = readString(item.message);
      const source = readString(item.source);
      const severity = item.severity === "warning" || item.severity === "error"
        ? item.severity
        : "warning";

      if (!key || !message || !source) {
        return null;
      }

      return { key, message, source, severity };
    })
    .filter((warning): warning is EstimateCalculationWarning => !!warning);
}

function mapEstimateCalculationLineItem(
  record: DatabaseEstimateCalculationLineItemRecord
): EstimateCalculationLineItem {
  return {
    id: readString(record.id),
    calculationId: readString(record.calculation_id),
    sortOrder: readNumber(record.sort_order),
    lineKey: readString(record.line_key),
    label: readString(record.label),
    costCategory: readString(record.cost_category) as EstimateCalculationLineItem["costCategory"],
    sourceType: readString(record.source_type) as EstimateCalculationLineItem["sourceType"],
    quantity: readNullableNumber(record.quantity),
    unit: readString(record.unit),
    costRate: readNullableNumber(record.cost_rate),
    extendedCost: readNumber(record.extended_cost),
    rateItemId: readNullableString(record.rate_item_id),
    notes: readString(record.notes),
    metadata: normalizeJsonObject(record.metadata),
    createdAt: readString(record.created_at),
  };
}

function mapEstimateCalculation(
  record: DatabaseEstimateCalculationRecord
): EstimateCalculation {
  return {
    id: readString(record.id),
    estimateId: readString(record.estimate_id),
    calculationVersion: readNumber(record.calculation_version),
    rateSetId: readString(record.rate_set_id),
    status: readString(record.status) as EstimateCalculation["status"],
    pricingMode: readString(record.pricing_mode) as EstimateCalculation["pricingMode"],
    paymentMethod: readString(record.payment_method) as EstimateCalculation["paymentMethod"],
    targetMarginPct: readNullableNumber(record.target_margin_pct),
    processingFeePct: readNullableNumber(record.processing_fee_pct),
    contingencyPct: readNullableNumber(record.contingency_pct),
    overheadPct: readNullableNumber(record.overhead_pct),
    directCostSubtotal: readNullableNumber(record.direct_cost_subtotal),
    contingencyAmount: readNullableNumber(record.contingency_amount),
    overheadAmount: readNullableNumber(record.overhead_amount),
    totalEstimatedCost: readNullableNumber(record.total_estimated_cost),
    exactSellingPrice: readNullableNumber(record.exact_selling_price),
    minimumCharge: readNullableNumber(record.minimum_charge),
    minimumApplied: readBoolean(record.minimum_applied),
    roundedCustomerPrice: readNullableNumber(record.rounded_customer_price),
    overrideCustomerPrice: readNullableNumber(record.override_customer_price),
    overrideReason: readString(record.override_reason),
    finalCustomerPrice: readNumber(record.final_customer_price),
    grossProfitAmount: readNullableNumber(record.gross_profit_amount),
    grossMarginPct: readNullableNumber(record.gross_margin_pct),
    completenessStatus: readString(record.completeness_status) as EstimateCalculation["completenessStatus"],
    missingInputs: normalizeWarnings(record.missing_inputs),
    inputSnapshot: normalizeJsonObject(record.input_snapshot),
    calculationSnapshot: normalizeJsonObject(record.calculation_snapshot),
    approvedAt: readString(record.approved_at),
    approvedBy: readNullableString(record.approved_by),
    createdAt: readString(record.created_at),
    updatedAt: readString(record.updated_at),
    createdBy: readNullableString(record.created_by),
    updatedBy: readNullableString(record.updated_by),
  };
}

function mapEstimateCalculationWithLineItems(
  record: DatabaseEstimateCalculationWithLineItemsRecord,
  warningsOverride?: EstimateCalculationWarning[]
): EstimateCalculationWithLineItems {
  const calculation = mapEstimateCalculation(record);

  return {
    ...calculation,
    lineItems: Array.isArray(record.line_items)
      ? record.line_items.map((lineItem) => mapEstimateCalculationLineItem(lineItem))
      : [],
    warnings: warningsOverride || normalizeWarnings(
      isRecord(record.calculation_snapshot) ? record.calculation_snapshot.warnings : null
    ),
  };
}

function serializeManualCostLine(line: ManualEstimateCostLineInput) {
  return {
    line_key: line.lineKey.trim(),
    label: line.label.trim(),
    cost_category: line.costCategory,
    source_type: line.sourceType,
    quantity: line.quantity == null ? "" : String(line.quantity),
    unit: line.unit.trim(),
    cost_rate: line.costRate == null ? "" : String(line.costRate),
    extended_cost: line.extendedCost == null ? "" : String(line.extendedCost),
    rate_item_id: line.rateItemId || "",
    notes: line.notes.trim(),
    sort_order: String(line.sortOrder),
    coverage_keys: line.coverageKeys.filter((key) => key.trim().length > 0),
    customer_summary_label: line.customerSummaryLabel.trim(),
    metadata: line.metadata,
  };
}

function serializeCustomerSummaryLine(line: EstimateCustomerSummaryLineInput) {
  return {
    label: line.label.trim(),
    amount: String(line.amount),
    description: line.description.trim(),
  };
}

function serializeCalculateEstimatePricingInput(input: CalculateEstimatePricingInput) {
  return {
    payment_method: input.paymentMethod,
    target_margin_pct: input.targetMarginPct == null ? "" : String(input.targetMarginPct),
    override_customer_price: input.overrideCustomerPrice == null ? "" : String(input.overrideCustomerPrice),
    override_reason: input.overrideReason.trim(),
    manual_cost_lines: input.manualCostLines.map((line) => serializeManualCostLine(line)),
    customer_summary_lines: input.customerSummaryLines.map((line) => serializeCustomerSummaryLine(line)),
  };
}

export async function calculateOfficePricing(
  role: AppRole | null,
  estimateId: string,
  paymentMethod: EstimatePaymentMethod
): Promise<OfficePricingResult> {
  if (role !== "office") {
    throw new EstimateCalculationServiceError("Pricing access denied.", "FORBIDDEN");
  }

  const unavailable = new EstimateCalculationServiceError("Pricing unavailable. Request admin review.");
  try {
    const { data, error } = await supabase.rpc("calculate_estimate_pricing", {
      p_estimate_id: estimateId,
      p_payload: { payment_method: paymentMethod },
    });

    if (!error && isRecord(data) && (data.status === "complete" || data.status === "review_required")) {
      const price = data.final_customer_price;
      if (price === null || (typeof price === "number" && Number.isFinite(price) && price >= 0)) {
        return { finalCustomerPrice: price === null ? null : Number(price), status: data.status };
      }
    }
  } catch {
    // Transport failures may contain raw server details.
  }
  throw unavailable;
}

export const approvedPricingMessages = {
  missing_approval: "No approved price. Request owner or admin approval.",
  stale_approval: "Approved pricing is stale. Request a new calculation and approval.",
  review_required: "Pricing requires owner or admin review.",
  unavailable: "Approved pricing is unavailable. Request owner or admin review.",
  policy_uncleared: "Pricing policy has not cleared publication review.",
} as const;

export async function fetchApprovedOfficePrice(role: AppRole | null, estimateId: string):
  Promise<{ status: "ready"; price: number } | { status: keyof typeof approvedPricingMessages }> {
  if (role !== "office") throw new EstimateCalculationServiceError("Pricing access denied.", "FORBIDDEN");
  try {
    const { data, error } = await supabase.rpc("get_approved_estimate_price", { p_estimate_id: estimateId });
    if (!error && isRecord(data)) {
      const { status, final_customer_price: price } = data;
      if (status === "ready" && typeof price === "number" && Number.isFinite(price) && price > 0) {
        return { status, price };
      }
      if (typeof status === "string" && Object.prototype.hasOwnProperty.call(approvedPricingMessages, status)) {
        return { status: status as keyof typeof approvedPricingMessages };
      }
    }
  } catch {
    // Surface a safe unavailable result for transport errors.
  }
  return { status: "unavailable" };
}

export async function calculateEstimatePricing(
  role: AppRole | null,
  estimateId: string,
  input: CalculateEstimatePricingInput
) {
  requirePricingAccess(role);
  const { data, error } = await supabase.rpc("calculate_estimate_pricing", {
    p_estimate_id: estimateId,
    p_payload: serializeCalculateEstimatePricingInput(input),
  });

  if (error) {
    throw unwrapRpcError(error);
  }

  if (!isRecord(data) || !isCalculation(data.calculation)) {
    throw new EstimateCalculationServiceError(
      "The estimate calculation response was incomplete."
    );
  }

  const calculationRecord: DatabaseEstimateCalculationWithLineItemsRecord = { ...data.calculation };
  const warnings = normalizeWarnings(data.warnings);

  calculationRecord.line_items = Array.isArray(data.line_items)
    ? data.line_items as DatabaseEstimateCalculationLineItemRecord[]
    : [];

  return mapEstimateCalculationWithLineItems(calculationRecord, warnings);
}

export async function approveEstimateCalculation(role: AppRole | null, calculationId: string, reason = "",
  summary?: EstimateCustomerSummaryLineInput[]) {
  requirePricingAccess(role);
  const { data, error } = await supabase.rpc("approve_estimate_calculation", {
    p_calculation_id: calculationId,
    p_reason: reason.trim() || null,
    p_customer_summary: summary?.map(serializeCustomerSummaryLine) ?? null,
  });

  if (error) {
    throw unwrapRpcError(error);
  }

  if (!isRecord(data) || !isCalculation(data.calculation)) {
    throw new EstimateCalculationServiceError(
      "The estimate calculation approval response was incomplete."
    );
  }

  const calculationRecord: DatabaseEstimateCalculationWithLineItemsRecord = { ...data.calculation };
  calculationRecord.line_items = Array.isArray(data.line_items)
    ? data.line_items as DatabaseEstimateCalculationLineItemRecord[]
    : [];

  return mapEstimateCalculationWithLineItems(calculationRecord);
}

export async function fetchEstimateCalculations(role: AppRole | null, estimateId: string) {
  requirePricingAccess(role);
  const { data, error } = await supabase
    .from("estimate_calculations")
    .select(ESTIMATE_CALCULATION_SELECT)
    .eq("estimate_id", estimateId)
    .order("calculation_version", { ascending: false });

  if (error) {
    throw new EstimateCalculationServiceError(getErrorMessage(error));
  }

  return (data || []).map((record) => mapEstimateCalculation(record as DatabaseEstimateCalculationRecord));
}

export async function fetchEstimateCalculationById(role: AppRole | null, calculationId: string) {
  requirePricingAccess(role);
  const { data, error } = await supabase
    .from("estimate_calculations")
    .select(ESTIMATE_CALCULATION_WITH_LINES_SELECT)
    .eq("id", calculationId)
    .single();

  if (error) {
    throw new EstimateCalculationServiceError(getErrorMessage(error));
  }

  return mapEstimateCalculationWithLineItems(
    data as DatabaseEstimateCalculationWithLineItemsRecord
  );
}

export async function fetchLatestApprovedEstimateCalculation(role: AppRole | null, estimateId: string) {
  requirePricingAccess(role);
  const { data, error } = await supabase
    .from("estimate_calculations")
    .select(ESTIMATE_CALCULATION_WITH_LINES_SELECT)
    .eq("estimate_id", estimateId)
    .eq("status", "approved")
    .order("calculation_version", { ascending: false })
    .maybeSingle();

  if (error) {
    throw new EstimateCalculationServiceError(getErrorMessage(error));
  }

  if (!data) {
    return null;
  }

  return mapEstimateCalculationWithLineItems(
    data as DatabaseEstimateCalculationWithLineItemsRecord
  );
}
