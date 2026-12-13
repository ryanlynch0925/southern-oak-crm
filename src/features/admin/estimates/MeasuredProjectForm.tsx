import { useEffect, useState } from "react";
import { Card } from "../shared/AdminPrimitives";
import { fetchEstimateActualProjectDetails, upsertEstimateActualProjectDetails } from "./actualProjectDetailsService";
import { createEmptyActualProjectDetailsInput, type UpsertActualProjectDetailsInput as Input,
  type ActualProjectMeasuredSection as Section } from "./actualProjectDetailsTypes";

const emptySection: Section = {
  label: "", lengthFt: null, widthFt: null, squareFeet: null, thicknessIn: null,
  linearFeet: null, quantity: null, notes: "",
};
const measures = [
  ["lengthFt", "Length (ft)"], ["widthFt", "Width (ft)"], ["squareFeet", "Area (sq ft)"],
  ["thicknessIn", "Thickness (in)"], ["linearFeet", "Linear feet"], ["quantity", "Count"],
] as const;
const textFields = [
  ["projectType", "Project type"], ["tearOutUnit", "Tear-out unit"],
  ["gradingNotes", "Grading notes"], ["reinforcementType", "Reinforcement type"],
  ["reinforcementNotes", "Reinforcement notes"], ["finishType", "Finish"],
  ["finishNotes", "Finish notes"], ["equipmentNotes", "Equipment notes"],
  ["accessCondition", "Access"], ["accessNotes", "Access notes"],
  ["sitePreparationNotes", "Preparation notes"], ["estimatorNotes", "Estimator notes"],
] as const;
const switches = [["tearOutRequired", "Tear-out"], ["gradingRequired", "Grading"], ["pumpRequired", "Pump"]] as const;
const positive = (value: number | null) => value === null || Number.isFinite(value) && value > 0;

export default function MeasuredProjectForm({ id, projectType, onSave, onDirtyChange, disabled = false }: {
  id: string; projectType: string; onSave: () => void;
  onDirtyChange?: (dirty: boolean) => void; disabled?: boolean;
}) {
  const asphalt = projectType.trim().toLowerCase() === "asphalt";
  const [form, setForm] = useState<Input | null>(null);
  const [savedForm, setSavedForm] = useState<Input | null>(null);
  const dirty = form !== null && JSON.stringify(form) !== JSON.stringify(savedForm);
  const [status, setStatus] = useState("");
  const [busy, setBusy] = useState(false);
  const [reload, setReload] = useState(0);
  useEffect(() => {
    let active = true;
    setForm(null);
    setStatus("Loading measurements...");
    fetchEstimateActualProjectDetails(id).then(data => {
      if (!active) return;
      const initial = data ?? createEmptyActualProjectDetailsInput(projectType);
      setForm(initial);
      setSavedForm(initial);
      setStatus("");
    }).catch(() => { if (active) setStatus("Measurements unavailable. Reload to try again."); });
    return () => { active = false; };
  }, [id, reload, projectType]);

  function update<K extends keyof Input>(key: K, value: Input[K]) {
    if (!form || disabled || busy) return;
    const next = { ...form, [key]: value };
    setForm(next);
    onDirtyChange?.(JSON.stringify(next) !== JSON.stringify(savedForm));
  }
  function section(index: number, patch: Partial<Section>) {
    update("measuredSections", form.measuredSections.map((row, i) => i === index ? { ...row, ...patch } : row));
  }
  async function save() {
    if (!form || busy || disabled || !dirty) return;
    if (!form.projectType.trim() || !positive(form.actualThicknessIn) || !positive(form.tearOutQuantity)
      || form.measuredSections.some(row => !row.label.trim()
        || !measures.every(([key]) => positive(row[key]))
        || !measures.some(([key]) => key !== "thicknessIn" && row[key] !== null))) {
      setStatus("Enter a project type, label and positive measurements for each section.");
      return;
    }
    setBusy(true);
    try {
      const saved = await upsertEstimateActualProjectDetails(id, form);
      setForm(saved);
      setSavedForm(saved);
      onDirtyChange?.(false);
      setStatus(asphalt ? "Measurements saved for manual quote review." : "Measurements saved. Recalculate pricing if the inputs changed.");
      onSave();
    } catch (error) {
      setStatus(error instanceof Error ? error.message : "Unable to save measurements.");
    } finally { setBusy(false); }
  }

  return <Card><h3>Measured project details</h3>
    <p role="status">{status}</p>
    {!form ? <button type="button" onClick={() => setReload(value => value + 1)}>Reload measurements</button>
      : <form onSubmit={e => { e.preventDefault(); void save(); }}>
        <fieldset disabled={busy || disabled}>
          <div style={{ display: "grid", gap: 8, gridTemplateColumns: "repeat(auto-fit,minmax(185px,1fr))" }}>
            {textFields.filter(([key]) => !asphalt || !["reinforcementType", "reinforcementNotes"].includes(key)).map(([key, label]) => <label key={key}>{label}<input style={{ display: "block", width: "100%" }}
              value={form[key]} readOnly={asphalt && key==="projectType"} onChange={e => update(key, e.target.value)} /></label>)}
            {switches.filter(([key]) => !asphalt || key !== "pumpRequired").map(([key, label]) => <label key={key}>{label} <select
              value={form[key] === null ? "" : String(form[key])}
              onChange={e => update(key, e.target.value === "" ? null : e.target.value === "true")}>
              <option value="">Unknown</option><option value="true">Yes</option><option value="false">No</option>
            </select></label>)}
            {([["actualThicknessIn", "Default thickness (in)"], ["tearOutQuantity", "Tear-out quantity"]] as const)
              .map(([key, label]) => <label key={key}>{label} <input type="number" min="0" step="any"
                value={form[key] ?? ""} onChange={e => update(key, e.target.value === "" ? null : e.target.valueAsNumber)} /></label>)}
          </div>
          {form.measuredSections.map((row, i) => <fieldset key={i} style={{ marginTop: 10 }}>
            <legend>Section {i + 1}</legend>
            <label>Name <input value={row.label} onChange={e => section(i, { label: e.target.value })} /></label>{" "}
            <label>Notes <input value={row.notes} onChange={e => section(i, { notes: e.target.value })} /></label>
            <div style={{ display: "flex", flexWrap: "wrap", gap: 8 }}>
              {measures.map(([key, label]) => <label key={key}>{label} <input type="number" min="0" step="any"
                style={{ width: 90 }} value={row[key] ?? ""}
                onChange={e => section(i, { [key]: e.target.value === "" ? null : e.target.valueAsNumber })} /></label>)}
            </div>
            <button type="button" onClick={() => update("measuredSections", form.measuredSections.filter((_, j) => i !== j))}>Remove section</button>
          </fieldset>)}
          <button type="button" onClick={() => update("measuredSections", [...form.measuredSections, { ...emptySection }])}>Add section</button>{" "}
          <button type="submit" disabled={!dirty}>{busy ? "Saving..." : "Save measurements"}</button>{" "}
          <button type="button" disabled={!dirty} onClick={() => {
            setForm(savedForm);
            onDirtyChange?.(false);
            setStatus("Unsaved measurements discarded.");
          }}>Discard measurement changes</button>
        </fieldset>
      </form>}
  </Card>;
}
