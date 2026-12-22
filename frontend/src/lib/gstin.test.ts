import {
  computeGstinChecksumChar,
  isValidGstin,
  makeValidGstin,
} from './gstin';

function expect(cond: boolean, msg: string) {
  if (!cond) throw new Error(`Assertion failed: ${msg}`);
}

export function runGstinTestVectors() {
  const valid1 = makeValidGstin('29ABCDE1234F1Z');
  const valid2 = makeValidGstin('27PQRSX5678L1Z');
  const badChk =
    '29ABCDE1234F1Z' +
    (computeGstinChecksumChar('29ABCDE1234F1Z') === 'A' ? 'B' : 'A');

  expect(isValidGstin(valid1) === true, 'valid1 must pass');
  expect(isValidGstin(valid2) === true, 'valid2 must pass');
  expect(isValidGstin(badChk) === false, 'bad checksum must fail');
  expect(isValidGstin(makeValidGstin('99ABCDE1234F1Z')) === false, 'invalid state code 99 must fail');
  expect(isValidGstin('29ABCDE1234F1Z') === false, 'short GSTIN must fail');
  return { valid1, valid2 };
}
