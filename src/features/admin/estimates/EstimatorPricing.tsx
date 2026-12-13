import { useState } from "react";
import { canManagePricing, type AppRole } from "../auth/roles";
import { Card } from "../shared/AdminPrimitives";
import { approveEstimateCalculation, calculateEstimatePricing, calculateOfficePricing,
  fetchEstimateCalculations, fetchEstimateCalculationById, fetchApprovedOfficePrice, approvedPricingMessages } from "./estimateCalculationService";
import { fetchEstimateRateSets, fetchEstimateRateSetById, createEstimateRateSet,
  upsertEstimateRateItem, activateEstimateRateSet } from "./estimateRateService";
import type { EstimateRateSet, EstimateRateSetWithItems, EstimateRateMetadata } from "./estimateRateTypes";
import type { EstimateCalculation, EstimateCalculationWithLineItems, EstimatePaymentMethod } from "./estimateCalculationTypes";

export default function EstimatorPricing({ id, role, useApproved, onPricingInvalidated, disabled = false }: {
  id: string; role: AppRole; useApproved: (price: number, calculationId?: string) => void;
  onPricingInvalidated?: () => void; disabled?: boolean;
}) {
  const privileged = canManagePricing(role);
  const [method, setMethod] = useState<EstimatePaymentMethod>("cash");
  const [history, setHistory] = useState<EstimateCalculation[]>([]);
  const [review, setReview] = useState<EstimateCalculationWithLineItems | null>(null);
  const [override, setOverride] = useState("");
  const [reason, setReason] = useState("");
  const [approval, setApproval] = useState("");
  const [summary, setSummary] = useState<{ label: string; amount: string; description: string }[]>([]);
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  const [books, setBooks] = useState<EstimateRateSet[]>([]);
  const [book, setBook] = useState<EstimateRateSetWithItems | null>(null);

  async function run(action: () => Promise<void>) {
    if (busy || disabled) return;
    setBusy(true);
    setMessage("");
    try { await action(); }
    catch (error) {
      setMessage(privileged && error instanceof Error ? error.message : "Pricing unavailable. Request owner or admin review.");
    } finally { setBusy(false); }
  }

  function showVersion(version: EstimateCalculationWithLineItems | null) {
    setReview(version);
    setApproval("");
    const lines = version?.calculationSnapshot.customer_summary_lines;
    setSummary(Array.isArray(lines) ? lines.flatMap(line => (
      line && typeof line === "object" && !Array.isArray(line) ? [{
        label: typeof line.label === "string" ? line.label : "",
        amount: typeof line.amount === "number" ? String(line.amount) : "",
        description: typeof line.description === "string" ? line.description : "",
      }] : []
    )) : []);
  }

  async function applyOfficePrice() {
    const result = await fetchApprovedOfficePrice(role, id);
    if (result.status !== "ready") {
      onPricingInvalidated?.();
      setMessage(approvedPricingMessages[result.status]);
      return;
    }
    useApproved(result.price);
    setMessage("Approved total $" + result.price.toFixed(2) + " applied to the final estimate draft.");
  }

  async function approve() {
    if (!review || review.status !== "draft") return;
    if (summary.some(line => !line.label.trim() || !/^\d{1,10}(\.\d{1,2})?$/.test(line.amount))) {
      throw new Error("Enter a label and valid currency amount for every customer summary line.");
    }
    if (summary.length && summary.reduce((sum, line) => sum + Math.round(Number(line.amount) * 100), 0)
      !== Math.round(review.finalCustomerPrice * 100)) {
      throw new Error("Customer summary must equal the final customer price.");
    }
    showVersion(await approveEstimateCalculation(role, review.id, approval,
      summary.map(line => ({ ...line, amount: Number(line.amount) }))));
    setHistory(await fetchEstimateCalculations(role, id));
  }

  async function calculate() {
    showVersion(null);
    onPricingInvalidated?.();
    if (role === "office") {
      const result = await calculateOfficePricing(role, id, method);
      if (result.status === "review_required") {
        setMessage("Pricing requires owner or admin review. Review this estimate before setting a total.");
      } else if (result.finalCustomerPrice == null || result.finalCustomerPrice <= 0) {
        setMessage("Pricing unavailable. Request owner or admin review.");
      } else {
        setMessage("Draft customer price $" + result.finalCustomerPrice.toFixed(2) + ". Request owner or admin approval before publishing.");
      }
      return;
    }
    if (override && (!/^\d{1,10}(\.\d{1,2})?$/.test(override) || Number(override) <= 0 || !reason.trim())) {
      setMessage("Enter a positive override and a reason.");
      return;
    }
    showVersion(await calculateEstimatePricing(role, id, {
      paymentMethod: method, targetMarginPct: null, overrideCustomerPrice: override ? Number(override) : null,
      overrideReason: reason, manualCostLines: [], customerSummaryLines: [],
    }));
    setHistory(await fetchEstimateCalculations(role, id));
  }

  return <Card><h3>Pricing and approvals</h3>
    <p>Calculating creates a new draft and requires a new approval before publication.</p>
    <fieldset disabled={busy || disabled}>
      <label>Payment method <select value={method} onChange={e => setMethod(e.target.value as EstimatePaymentMethod)}>
        <option value="cash">Cash</option><option value="check">Check</option><option value="ach">ACH</option><option value="card">Card</option>
      </select></label>{" "}
      {privileged && <>
        <label>Override amount <input inputMode="decimal" value={override} onChange={e => setOverride(e.target.value)} /></label>{" "}
        <label>Override reason <input value={reason} maxLength={1000} onChange={e => setReason(e.target.value)} /></label>{" "}
      </>}
      <button type="button" onClick={() => void run(calculate)}>Calculate draft</button>
      {role === "office" && <button type="button" onClick={() => void run(applyOfficePrice)}>Apply current approved price</button>}
      {privileged && <>
        <p><button type="button" onClick={() => void run(async () => setHistory(await fetchEstimateCalculations(role, id)))}>Load history</button>{" "}
        <label>Calculation history <select value={review?.id ?? ""} onChange={e => {
          const value = e.target.value;
          if (!value) showVersion(null);
          else void run(async () => { showVersion(await fetchEstimateCalculationById(role, value)); });
        }}>
          <option value="">Select version</option>
          {history.map(row => <option key={row.id} value={row.id}>Version {row.calculationVersion} · {row.status}</option>)}
        </select></label></p>
        {review && <>
          <p>Version {review.calculationVersion} · {review.pricingMode} · {review.completenessStatus} · {"$" + review.finalCustomerPrice.toFixed(2)}</p>
          {[...new Set([...review.missingInputs, ...review.warnings].map(w => w.message))]
            .map(warning => <p key={warning}>{warning}</p>)}
          <ul>{review.lineItems.map(line => <li key={line.id}>{line.label} · {line.quantity} {line.unit} · {"$" + line.extendedCost.toFixed(2)}</li>)}</ul>
          {review.status === "draft" && <>
            <fieldset>
              <legend>Customer-facing summary</legend>
              <p>Review the amounts intended for the customer. Their sum must match the final price.</p>
              {summary.map((line, i) => <div key={i}>
                {(["label", "amount", "description"] as const).map(key => <label key={key}>
                  {key === "label" ? "Summary label" : key === "amount" ? "Summary amount" : "Summary description"} {i+1}
                  <input value={line[key]} maxLength={key === "description" ? 1000 : key === "label" ? 200 : 13}
                    inputMode={key === "amount" ? "decimal" : "text"} onChange={e => {
                      const value = e.target.value;
                      setSummary(rows => rows.map((row, j) => j === i ? { ...row, [key]: value } : row));
                    }} />
                </label>)}
                <button type="button" onClick={() => setSummary(rows => rows.filter((_, j) => j !== i))}>Remove line {i+1}</button>
              </div>)}
              <button type="button" disabled={summary.length >= 50}
                onClick={() => setSummary(rows => [...rows, { label: "", amount: "", description: "" }])}>Add summary line</button>
            </fieldset>
            <label>Approval reason for warnings, fallback or overrides
              <input value={approval} maxLength={1000} onChange={e => setApproval(e.target.value)} /></label>{" "}
            <button type="button" onClick={() => void run(approve)}>Approve this version</button>
          </>}
          {review.status === "approved" && <button type="button"
            onClick={() => useApproved(review.finalCustomerPrice, review.id)}>Use approved total in quote</button>}
        </>}
        <details><summary>Internal rate books</summary>
          <p>Activation enables draft calculations. Publication requires separate pricing policy approval.</p>
          <button type="button" onClick={() => void run(async () => setBooks(await fetchEstimateRateSets(role)))}>Load rate books</button>{" "}
          <label>Version <select value={book?.id ?? ""} onChange={e => {
            const value = e.target.value;
            if (value) void run(async () => setBook(await fetchEstimateRateSetById(role, value)));
            else setBook(null);
          }}><option value="">Select version</option>
            {books.map(row => <option key={row.id} value={row.id}>{row.name} v{row.versionNumber} · {row.status}</option>)}
          </select></label>
          <form onSubmit={e => {
            e.preventDefault();
            const data = new FormData(e.currentTarget);
            void run(async () => {
              const saved = await createEstimateRateSet(role, { name: String(data.get("name")), versionNumber: Number(data.get("version")),
                effectiveFrom: "", effectiveTo: "", notes: "" });
              setBooks(await fetchEstimateRateSets(role));
              setBook(await fetchEstimateRateSetById(role, saved.id));
            });
          }}><label>Name <input required name="name" /></label>{" "}
            <label>Version <input required type="number" min="1" name="version" /></label>{" "}
            <button type="submit">Create draft book</button></form>
          {book && <ul>{book.items.map(item => <li key={item.id}>{item.rateKey} · {item.label} · {item.rateAmount} {item.unit}
            <details><summary>Rate configuration</summary><pre style={{ whiteSpace: "pre-wrap" }}>{JSON.stringify(item.metadata, null, 2)}</pre></details>
          </li>)}</ul>}
          {book?.status === "draft" && <>
            <form key={book.id} onSubmit={e => {
              e.preventDefault();
              const data = new FormData(e.currentTarget);
              const value = (key: string) => String(data.get(key) ?? "");
              void run(async () => {
                const metadata = JSON.parse(value("metadata")) as EstimateRateMetadata;
                if (!metadata || typeof metadata !== "object" || Array.isArray(metadata)) throw new Error("Expected a JSON object for metadata.");
                const treatment = value("treatment");
                if (treatment) metadata.charge_treatment = treatment;
                const method = value("method");
                if (method !== "flat" && method !== "per_unit" && method !== "percentage") return;
                const previous = book.items.find(item => item.rateKey === value("key").trim());
                await upsertEstimateRateItem(role, book.id, {
                  id: previous?.id, rateKey: value("key"), label: value("label"), category: value("category"),
                  projectType: value("project"), unit: value("unit"), pricingMethod: method,
                  rateAmount: Number(value("amount")), minimumCharge: value("minimum") ? Number(value("minimum")) : null,
                  description: previous?.description ?? "", sortOrder: previous?.sortOrder ?? book.items.length, metadata,
                });
                setBook(await fetchEstimateRateSetById(role, book.id));
              });
            }}>
              <p>Use the same key to update an item in a draft.</p>
              <label>Rate key <input required name="key" /></label>{" "}
              <label>Label <input required name="label" /></label>{" "}
              <label>Category <input name="category" /></label>{" "}
              <label>Project type <input name="project" /></label>{" "}
              <label>Method <select name="method"><option>flat</option><option>per_unit</option><option>percentage</option></select></label>{" "}
              <label>Unit <input name="unit" /></label>{" "}
              <label>Rate <input required name="amount" type="number" min="0" step=".0001" /></label>{" "}
              <label>Minimum <input name="minimum" type="number" min="0" step=".01" /></label>{" "}
              <label>Charge treatment <select name="treatment">
                <option value="">Standard treatment or metadata</option>
                <option value="pass_through">Pass-through (pricing gated)</option>
              </select></label>{" "}
              <label>Metadata <textarea name="metadata" defaultValue="{}" /></label>{" "}
              <button type="submit">Save rate</button>
            </form>
            <button type="button" onClick={() => {
              if (!window.confirm("Activate this rate book and retire the current active version?")) return;
              void run(async () => {
                await activateEstimateRateSet(role, book.id);
                setBooks(await fetchEstimateRateSets(role));
                setBook(await fetchEstimateRateSetById(role, book.id));
              });
            }}>Activate draft book</button>
          </>}
        </details>
      </>}
    </fieldset>
    <p role="status">{message}</p>
  </Card>;
}
