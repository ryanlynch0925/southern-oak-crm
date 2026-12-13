export type EstimateCalculationStatus = "draft" | "approved" | "superseded";

export type EstimatePricingMode = "cost_based" | "fallback";

export type EstimatePaymentMethod = "cash" | "check" | "ach" | "card";

export type EstimateCostCategory =
  | "materials"
  | "labor"
  | "equipment"
  | "subcontractors"
  | "disposal_fees"
  | "other";

export type EstimateCalculationSourceType =
  | "rate_book"
  | "actual_job_cost"
  | "manual_input"
  | "calculated_quantity";

export type EstimateCalculationJson =
  | string
  | number
  | boolean
  | null
  | EstimateCalculationJson[]
  | { [key: string]: EstimateCalculationJson };

export interface EstimateCalculationJsonObject {
  [key: string]: EstimateCalculationJson;
}

export interface EstimateCalculationWarning {
  key: string;
  message: string;
  source: string;
  severity: "warning" | "error";
}

export interface EstimateCalculationCustomerSummaryLine {
  label: string;
  amount: number;
  description: string;
}

export interface EstimateCalculationLineItem {
  id: string;
  calculationId: string;
  sortOrder: number;
  lineKey: string;
  label: string;
  costCategory: EstimateCostCategory;
  sourceType: EstimateCalculationSourceType;
  quantity: number | null;
  unit: string;
  costRate: number | null;
  extendedCost: number;
  rateItemId: string | null;
  notes: string;
  metadata: EstimateCalculationJsonObject;
  createdAt: string;
}

export interface EstimateCalculation {
  id: string;
  estimateId: string;
  calculationVersion: number;
  rateSetId: string;
  status: EstimateCalculationStatus;
  pricingMode: EstimatePricingMode;
  paymentMethod: EstimatePaymentMethod;
  targetMarginPct: number | null;
  processingFeePct: number | null;
  contingencyPct: number | null;
  overheadPct: number | null;
  directCostSubtotal: number | null;
  contingencyAmount: number | null;
  overheadAmount: number | null;
  totalEstimatedCost: number | null;
  exactSellingPrice: number | null;
  minimumCharge: number | null;
  minimumApplied: boolean;
  roundedCustomerPrice: number | null;
  overrideCustomerPrice: number | null;
  overrideReason: string;
  finalCustomerPrice: number;
  grossProfitAmount: number | null;
  grossMarginPct: number | null;
  completenessStatus: "complete" | "incomplete";
  missingInputs: EstimateCalculationWarning[];
  inputSnapshot: EstimateCalculationJsonObject;
  calculationSnapshot: EstimateCalculationJsonObject;
  approvedAt: string;
  approvedBy: string | null;
  createdAt: string;
  updatedAt: string;
  createdBy: string | null;
  updatedBy: string | null;
}

export interface EstimateCalculationWithLineItems extends EstimateCalculation {
  lineItems: EstimateCalculationLineItem[];
  warnings: EstimateCalculationWarning[];
}

export interface ManualEstimateCostLineInput {
  lineKey: string;
  label: string;
  costCategory: EstimateCostCategory;
  sourceType: EstimateCalculationSourceType;
  quantity: number | null;
  unit: string;
  costRate: number | null;
  extendedCost: number | null;
  rateItemId: string | null;
  notes: string;
  sortOrder: number;
  coverageKeys: string[];
  customerSummaryLabel: string;
  metadata: EstimateCalculationJsonObject;
}

export interface EstimateCustomerSummaryLineInput {
  label: string;
  amount: number;
  description: string;
}

export interface CalculateEstimatePricingInput {
  paymentMethod: EstimatePaymentMethod;
  targetMarginPct: number | null;
  overrideCustomerPrice: number | null;
  overrideReason: string;
  manualCostLines: ManualEstimateCostLineInput[];
  customerSummaryLines: EstimateCustomerSummaryLineInput[];
}

export interface OfficePricingResult {
  finalCustomerPrice: number | null;
  status: "complete" | "review_required";
}
