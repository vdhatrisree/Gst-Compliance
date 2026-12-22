export const VALID_STATE_CODES = new Set([
  '01', '02', '03', '04', '05', '06', '07', '08', '09', '10',
  '11', '12', '13', '14', '15', '16', '17', '18', '19', '20',
  '21', '22', '23', '24', '26', '27', '28', '29', '30', '31',
  '32', '33', '34', '35', '36', '37', '38', '97',
]);

const GSTIN_CHARS = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';
const GSTIN_REGEX = /^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/;

export function computeGstinChecksumChar(first14: string): string | null {
  if (!first14 || first14.length !== 14) return null;
  const upper = first14.toUpperCase();
  let total = 0;
  for (let i = 0; i < 14; i++) {
    const code = GSTIN_CHARS.indexOf(upper[i]);
    if (code < 0) return null;
    const factor = i % 2 === 0 ? 1 : 2;
    const prod = code * factor;
    total += Math.floor(prod / 36) + (prod % 36);
  }
  const chk = (36 - (total % 36)) % 36;
  return GSTIN_CHARS[chk];
}

export function isValidGstin(gstin: string): boolean {
  const g = gstin.trim().toUpperCase();
  if (g.length !== 15) return false;
  if (!GSTIN_REGEX.test(g)) return false;
  if (!VALID_STATE_CODES.has(g.slice(0, 2))) return false;
  return g[14] === computeGstinChecksumChar(g.slice(0, 14));
}

export function makeValidGstin(first14: string): string {
  const chk = computeGstinChecksumChar(first14);
  if (!chk) throw new Error(`Invalid 14-char GSTIN prefix: ${first14}`);
  return first14.toUpperCase() + chk;
}

