/** Which keys the app knows. Apart from the code that reads them, so a window can show the names. */
export type SecretID = "twelveData" | "goldAPI" | "databento" | "financialJuice" | "anthropic";
export const SECRETS: SecretID[] = ["twelveData", "goldAPI", "databento", "financialJuice", "anthropic"];
export type SourceChoice = "none" | "free" | "demo" | "databento" | "bridge";
export const sourceAr: Record<SourceChoice, string> = { none: "دون مصدر", free: "أسعار مرجعية مجانية", demo: "محاكاة تجريبية", databento: "Databento مباشر", bridge: "إضافة Bookmap أو ATAS" };
