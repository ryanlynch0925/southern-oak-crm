import { supabase } from "../../lib/supabase";

export interface ContactDetails {
  name: string;
  phone: string;
  message: string;
}

export function contactError({ name, phone, message }: ContactDetails) {
  if (name.trim().length < 2 || name.length > 100 || /[\x00-\x1f\x7f]/.test(name)) {
    return "Enter your name using 2 to 100 characters.";
  }
  if (phone.length > 30 || !/^\+?[\d ().-]+$/.test(phone) || !/^1?\d{10}$/.test(phone.replace(/\D/g, ""))) {
    return "Enter a 10-digit phone number, with or without the US country code.";
  }
  if (message.trim().length < 5 || message.length > 2000 || /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/.test(message)) {
    return "Enter a message using 5 to 2,000 characters.";
  }
  return "";
}

export async function submitContact(id: string, details: ContactDetails) {
  const { data, error } = await supabase.rpc("submit_contact_inquiry", {
    p_request_id: id,
    p_name: details.name.trim(),
    p_phone: details.phone.trim(),
    p_message: details.message.trim(),
  }).abortSignal(AbortSignal.timeout(20000));
  if (error || data !== true) throw new Error("Unconfirmed inquiry");
}
