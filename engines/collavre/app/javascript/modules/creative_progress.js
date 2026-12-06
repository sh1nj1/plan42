// @ts-check

/**
 * Whether a progress value (0..1, possibly a numeric string) counts as done.
 * @param {unknown} value
 * @returns {boolean}
 */
export function isProgressComplete(value) {
  const numeric = Number(value);
  return !Number.isNaN(numeric) && numeric >= 1;
}

/**
 * The checkbox baseline (0 or 1) for a creative's original progress.
 * @param {unknown} originalProgress
 * @returns {0 | 1}
 */
export function progressBaselineValueFrom(originalProgress) {
  return isProgressComplete(originalProgress) ? 1 : 0;
}

/**
 * Whether toggling the checkbox to `checked` changes the stored progress.
 * @param {unknown} originalProgress
 * @param {boolean} checked
 * @returns {boolean}
 */
export function progressValueChangedFrom(originalProgress, checked) {
  const baseline = progressBaselineValueFrom(originalProgress);
  const current = checked ? 1 : 0;
  return current !== baseline;
}
