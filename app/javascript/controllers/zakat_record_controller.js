import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = ["tools", "date", "amount", "input", "count"];
  static values = { count: String };

  connect() {
    this.toolsTarget.hidden = false;
    this.refresh();
  }

  add() {
    const date = this.dateTarget.value;
    const amount = this.amountTarget.value;
    if (!date || !this.dateTarget.reportValidity()) {
      this.dateTarget.focus();
      return;
    }
    if (amount === "" || !this.amountTarget.reportValidity()) {
      this.amountTarget.focus();
      return;
    }

    const lines = this.lines.filter(
      (line) => line.split(",")[0].trim() !== date,
    );
    this.inputTarget.value = [...lines, `${date}, ${amount}`].join("\n");
    this.inputTarget.dispatchEvent(new Event("input", { bubbles: true }));
    this.dateTarget.value = "";
    this.amountTarget.value = "";
    this.dateTarget.focus();
    this.refresh();
  }

  refresh() {
    this.countTarget.textContent = this.countValue.replace(
      "__total__",
      this.lines.length,
    );
  }

  get lines() {
    return this.inputTarget.value.split(/\r?\n/).filter((line) => line.trim());
  }
}
