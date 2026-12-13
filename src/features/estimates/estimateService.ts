import { supabase } from "../../lib/supabase";

export async function getPublicAsphaltAvailability() {
  const { data, error } = await supabase.rpc("public_asphalt_intake_available")
    .abortSignal(AbortSignal.timeout(5000));
  return !error && data === true;
}

export class AsphaltIntakeUnavailableError extends Error {
  constructor() {
    super("New asphalt inquiries are unavailable online. Call (404) 861-4594 for help.");
  }
}

export async function submitPublicEstimate(payload: Record<string, unknown>, token: string) {
  const { data, error } = await supabase.rpc("submit_estimate_intake", {
    payload, p_token: token,
  }).abortSignal(AbortSignal.timeout(30000));
  if (error?.code === "P3901") throw new AsphaltIntakeUnavailableError();
  if (error || typeof data !== "string" || !/^[0-9a-f-]{36}$/i.test(data)) {
    throw new Error("Unconfirmed estimate");
  }
  return data;
}

export async function saveFeedback(id: string, token: string, reason: string, comment: string) {
  const { data, error } = await supabase.rpc("save_intake_feedback", {
    p_estimate_id: id, p_token: token, p_reason: reason, p_comment: comment.trim(),
  }).abortSignal(AbortSignal.timeout(20000));
  if (error || data !== true) throw new Error("Unconfirmed feedback");
}
