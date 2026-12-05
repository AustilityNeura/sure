import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = [
    "step",
    "choices",
    "assetChoices",
    "choice",
    "date",
    "market",
    "progress",
    "reviewActions",
    "back",
    "next",
    "error",
    "recap",
    "dateRecap",
    "recapItem",
    "analysis",
    "estimate",
    "stale",
    "confirmation",
    "attestation",
    "save",
  ];

  static values = {
    initial: String,
    dateHelp: String,
    assetHelp: String,
    assetChoicesUrl: String,
    assetLoadError: String,
    kindHelp: String,
    marketHelp: String,
    analysisError: String,
  };

  connect() {
    this.currentKey = this.initialValue;
    this.dirty = false;
    this.returnToReview = false;
    this.element.noValidate = true;
    this.choicesTarget.hidden = false;
    this.recapTarget.hidden = false;
    this.progressTarget.hidden = false;
    this.stepsByKey = new Map(
      this.stepTargets.map((step) => [step.dataset.step, step]),
    );
    this.updateFields();
    this.show(this.currentKey, { focus: this.hasAnalysisTarget });
  }

  disconnect() {
    this.assetRequest?.abort();
    this.element.noValidate = false;
  }

  get selectedKeys() {
    return new Set(
      this.choiceTargets
        .filter((choice) => choice.checked)
        .map((choice) => choice.dataset.choice),
    );
  }

  get steps() {
    const selected = this.selectedKeys;
    return this.stepTargets.filter((step) => {
      const key = step.dataset.step;
      return (
        step.dataset.optional !== "true" ||
        selected.has(key) ||
        key === this.currentKey
      );
    });
  }

  async next() {
    if (!this.validate(this.currentKey)) return;

    if (
      this.currentKey === "date" &&
      this.dateTarget.value !== this.assetChoicesDate
    ) {
      if (this.assetRequest || !(await this.loadAssetChoices())) return;
      this.returnToReview = false;
    }

    if (this.returnToReview) {
      this.returnToReview = false;
      this.show("review", { focus: true, direction: 1 });
      return;
    }

    const steps = this.steps;
    const index = steps.indexOf(this.stepsByKey.get(this.currentKey));
    if (steps[index + 1])
      this.show(steps[index + 1].dataset.step, { focus: true, direction: 1 });
  }

  get assetChoicesDate() {
    return this.assetChoicesTarget.firstElementChild.dataset.zakatRecordsDate;
  }

  async loadAssetChoices() {
    const date = this.dateTarget.value;
    const request = new AbortController();
    this.assetRequest = request;
    this.nextTarget.disabled = true;
    this.errorTarget.hidden = true;

    try {
      const url = new URL(this.assetChoicesUrlValue, window.location.origin);
      url.searchParams.set("date", date);
      const response = await fetch(url, { signal: request.signal });
      if (!response.ok) throw new Error();
      const document = new DOMParser().parseFromString(
        await response.text(),
        "text/html",
      );
      const choices = document.querySelector("[data-zakat-records-date]");
      if (choices?.dataset.zakatRecordsDate !== date) throw new Error();
      if (this.currentKey !== "date" || this.dateTarget.value !== date)
        return false;

      const selected = this.selectedKeys;
      for (const choice of choices.querySelectorAll("[data-choice]")) {
        const key = choice.dataset.choice;
        if (!this.stepsByKey.has(key)) choice.closest("label").remove();
        else choice.checked = selected.has(key);
      }
      this.assetChoicesTarget.replaceChildren(choices);
      for (const confirmation of this.element.querySelectorAll(
        "[data-zakat-date-confirmation]",
      )) {
        confirmation.checked = false;
      }
      this.updateFields();
      return true;
    } catch {
      if (!request.signal.aborted && this.currentKey === "date") {
        this.showError(this.assetLoadErrorValue);
      }
      return false;
    } finally {
      this.assetRequest = null;
      this.nextTarget.disabled = false;
    }
  }

  back() {
    if (this.returnToReview) {
      this.returnToReview = false;
      this.show("review", { focus: true, direction: -1 });
      return;
    }

    const steps = this.steps;
    const index = steps.indexOf(this.stepsByKey.get(this.currentKey));
    if (steps[index - 1])
      this.show(steps[index - 1].dataset.step, { focus: true, direction: -1 });
  }

  jump({ currentTarget }) {
    const key = currentTarget.dataset.step;
    if (!this.stepsByKey.has(key) || key === this.currentKey) return;

    this.returnToReview = key !== "assets";
    this.show(key, { focus: true, direction: -1 });
  }

  answerChanged({ target }) {
    if (target === this.attestationTarget) {
      this.updateReview();
      return;
    }
    if (target.name === "review[fifo_confirmed]") {
      this.attestationTarget.checked = false;
      if (this.hasAnalysisTarget) this.dirty = true;
      this.updateReview();
      return;
    }
    if (target.hasAttribute("data-zakat-history-draft")) return;
    if (!target.name && !target.dataset.choice) return;

    this.errorTarget.hidden = true;
    if (this.hasAnalysisTarget) {
      this.dirty = true;
      this.attestationTarget.checked = false;
    }
    if (target.dataset.choice || target.hasAttribute("data-zakat-kind"))
      this.updateFields();
    if (target === this.dateTarget) this.updateEvidenceDates();
    this.updateReview();
  }

  submit(event) {
    if (this.currentKey !== "review") {
      event.preventDefault();
      this.next();
      return;
    }

    if (this.dateTarget.value !== this.assetChoicesDate) {
      event.preventDefault();
      this.show("date", { focus: true, direction: -1 });
      return;
    }

    const keys = this.steps.map((step) => step.dataset.step);
    keys.splice(-1, 0, "evidence");
    for (const key of keys) {
      if (!this.validate(key)) {
        event.preventDefault();
        return;
      }
    }
    if (event.submitter === this.saveTarget && this.saveTarget.disabled) {
      event.preventDefault();
      this.showError(this.analysisErrorValue);
    }
  }

  show(key, { focus = false, direction = 0 } = {}) {
    const step = this.stepsByKey.get(key);
    this.currentKey = key;
    for (const candidate of this.stepTargets)
      candidate.hidden = candidate !== step;
    this.errorTarget.hidden = true;
    this.nextTarget.hidden = key === "review";
    this.reviewActionsTarget.hidden = key !== "review";
    this.backTarget.hidden = key === "date" && !this.returnToReview;
    if (key === "review") this.renderRecap();
    this.updateReview();

    if (direction) this.animate(step, direction);
    if (focus) {
      requestAnimationFrame(() => {
        if (!step.isConnected || step.hidden) return;
        const heading = step.querySelector("h2");
        heading.focus({ preventScroll: true });
        this.progressTarget.parentElement.scrollIntoView({ block: "start" });
      });
    }
  }

  updateProgress() {
    let stage = "1";
    if (
      this.currentKey === "review" ||
      this.currentKey === "evidence" ||
      this.currentKey.startsWith("history-")
    )
      stage = "2";
    if (this.currentKey === "review" && this.hasCurrentEstimate) stage = "3";
    for (const item of this.progressTarget.querySelectorAll("[data-stage]")) {
      if (item.dataset.stage === stage)
        item.setAttribute("aria-current", "step");
      else item.removeAttribute("aria-current");
    }
  }

  updateFields() {
    const selected = this.selectedKeys;
    for (const step of this.stepTargets) {
      if (step.dataset.accountStep) {
        const key = step.dataset.accountStep;
        const kind = this.stepsByKey
          .get(key)
          .querySelector("[data-zakat-kind]");
        const enabled =
          selected.has(key) && ["cash", "rent"].includes(kind.value);
        step.querySelector("[data-zakat-history-fields]").disabled = !enabled;
        const link = this.element.querySelector(
          `[data-zakat-history-account="${key}"]`,
        );
        if (link) link.hidden = !enabled;
      }
      const fields = step.querySelector("[data-zakat-wizard-fields]");
      if (!fields) continue;
      fields.disabled = !selected.has(step.dataset.step);
    }
    this.updateEvidenceDates();
  }

  updateEvidenceDates() {
    for (const input of this.element.querySelectorAll(
      "[data-zakat-evidence-date]",
    ))
      input.max = this.dateTarget.value;
    const date = new Date(`${this.dateTarget.value}T00:00:00Z`);
    if (Number.isNaN(date.valueOf())) return;
    date.setUTCDate(date.getUTCDate() - 1);
    for (const input of this.element.querySelectorAll(
      "[data-zakat-reference-date]",
    )) {
      input.max = date.toISOString().slice(0, 10);
    }
  }

  validate(key) {
    const exists = this.selectedKeys.size > 0;
    if (key === "assets" && !exists) {
      if (this.currentKey !== key)
        this.show(key, { focus: true, direction: -1 });
      this.showError(this.assetHelpValue);
      return false;
    }

    const step = this.stepsByKey.get(key);
    if (
      key === "date" &&
      this.dateTarget.validity.valid &&
      !this.marketTarget.value
    ) {
      if (this.currentKey !== key) this.show(key, { direction: -1 });
      this.showError(this.marketHelpValue);
      step.querySelector('[data-select-target="button"]').focus();
      return false;
    }
    const kind = step.querySelector("[data-zakat-kind]");
    if (kind && !kind.matches(":disabled") && !kind.value) {
      if (this.currentKey !== key) this.show(key, { direction: -1 });
      this.showError(this.kindHelpValue);
      step.querySelector('[data-select-target="button"]').focus();
      return false;
    }
    const invalid = step.querySelector(
      ":is(input, select, textarea)[name]:invalid:not(:disabled)",
    );
    if (!invalid) return true;

    if (this.currentKey !== key) this.show(key, { direction: -1 });
    if (key === "date" && !this.dateTarget.validity.valid)
      this.showError(this.dateHelpValue);
    for (
      let details = invalid.closest("details");
      details;
      details = details.parentElement.closest("details")
    )
      details.open = true;
    invalid.reportValidity();
    return false;
  }

  renderRecap() {
    const date = new Date(`${this.dateTarget.value}T00:00:00`);
    const label = Number.isNaN(date.valueOf())
      ? ""
      : new Intl.DateTimeFormat(document.documentElement.lang, {
          dateStyle: "medium",
        }).format(date);
    this.dateRecapTarget.textContent = label;
    const selected = this.selectedKeys;
    const locale = document.documentElement.lang;
    const shareFormat = new Intl.NumberFormat(locale, {
      style: "percent",
      maximumFractionDigits: 2,
    });
    for (const item of this.recapItemTargets) {
      const key = item.dataset.choice;
      item.hidden = !selected.has(key);
      if (item.hidden) continue;

      const step = this.stepsByKey.get(key);
      const kind = step.querySelector("[data-zakat-kind]");
      const share = step.querySelector('input[name$="[share]"]');
      const detail = item.querySelector("[data-recap-detail]");
      if (kind) {
        const ownership =
          share && !share.disabled && share.value
            ? shareFormat.format(Number(share.value) / 100)
            : "";
        const label = step
          .querySelector('[data-select-target="button"]')
          .textContent.trim();
        detail.textContent = [label, ownership].filter(Boolean).join(" · ");
      }
    }
  }

  get hasCurrentEstimate() {
    return this.saveTarget.dataset.available === "true" && !this.dirty;
  }

  updateReview() {
    const available = this.hasCurrentEstimate;
    this.updateProgress();
    if (this.hasAnalysisTarget) this.analysisTarget.hidden = this.dirty;
    if (this.hasEstimateTarget) this.estimateTarget.hidden = this.dirty;
    this.staleTarget.hidden = !this.dirty;
    this.confirmationTarget.hidden = !available;
    this.saveTarget.hidden = !available;
    this.saveTarget.disabled = !available || !this.attestationTarget.checked;
  }

  showError(message) {
    this.errorTarget.textContent = message;
    this.errorTarget.hidden = false;
  }

  animate(element, direction) {
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;

    const rtl = getComputedStyle(this.element).direction === "rtl";
    const distance = direction * (rtl ? -8 : 8);
    element.animate(
      [
        { opacity: 0.8, transform: `translateX(${distance}px)` },
        { opacity: 1, transform: "translateX(0)" },
      ],
      { duration: 160, easing: "ease-out" },
    );
  }
}
