const rx = /db-[A-Za-z0-9]{6,}|fj_[A-Za-z0-9_-]{4,}|sk-ant-[A-Za-z0-9_-]{6,}|(?:apikey|api_key|token|x-api-key|authorization)["'=: ]+[^\s"'&|]{4,}/gi;
/** Removes anything that looks like a credential before text reaches a log. */
export const redact = (s: string) => s.replace(rx, "[محجوب]");
