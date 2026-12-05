import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static values = {
    movements: Object,
    account: String,
    currency: String,
    unavailable: String,
    openingLabel: String,
    openingRemove: String,
    missing: String,
  };

  connect() {
    for (const editor of this.element.querySelectorAll("[data-history-editor]"))
      this.renderRows(editor);
  }

  limitDate({ target }) {
    const editor = target.closest("[data-history-editor]");
    const date = editor.querySelector("[data-history-date]");
    if (date && this.movementsValue[target.value])
      date.max = this.movementsValue[target.value].date;
  }

  add({ currentTarget }) {
    const editor = currentTarget.closest("[data-history-editor]");
    const field = editor.dataset.historyEditor;
    const fields = Array.from(
      editor.querySelectorAll(
        "[data-history-movement], [data-history-source], [data-history-date], [data-history-amount]",
      ),
    );
    const error = editor.querySelector("[data-history-error]");
    error.textContent = "";
    const missing = fields.find((input) => !input.value);
    if (missing) {
      error.textContent = this.missingValue;
      const trigger = missing
        .closest('[data-controller~="select"]')
        ?.querySelector("button");
      (trigger || missing).focus();
      return;
    }
    if (fields.some((input) => !input.reportValidity())) return;

    const row = fields.map((input) => input.value);
    const existing = this.rows(editor);
    if (field !== "opening_lots") {
      const count = row.length - 1;
      const index = existing.findIndex((entry) =>
        row
          .slice(0, count)
          .every((value, position) => entry[position] === value),
      );
      if (index !== -1) existing.splice(index, 1);
    }
    this.writeRows(editor, [...existing, row]);
    for (const input of fields.filter((field) => field.type !== "hidden"))
      input.value = "";
    if (field === "opening_lots") this.refreshOpeningChoices();
  }

  remove({ currentTarget }) {
    const editor = currentTarget.closest("[data-history-editor]");
    const index = Number(currentTarget.closest("li").dataset.historyIndex);
    const rows = this.rows(editor);
    rows.splice(index, 1);
    this.writeRows(editor, rows);
    if (editor.dataset.historyEditor === "opening_lots") {
      const spending = this.element.querySelector(
        '[data-history-editor="spending_sources"]',
      );
      const choices = this.rows(spending);
      const prefix = `opening-${this.accountValue}-`;
      const linked = choices.flatMap(([expense, source, amount]) => {
        if (!source?.startsWith(prefix)) return [[expense, source, amount]];
        const opening = Number(source.slice(prefix.length));
        if (opening === index + 1) return [];
        return [
          [
            expense,
            opening > index + 1 ? `${prefix}${opening - 1}` : source,
            amount,
          ],
        ];
      });
      if (linked.length !== choices.length)
        editor.querySelector("[data-history-error]").textContent =
          this.openingRemoveValue;
      this.writeRows(spending, linked);
      this.refreshOpeningChoices();
    }
    editor.querySelector('[data-action="zakat-history#add"]')?.focus();
  }

  rows(editor) {
    return editor
      .querySelector("[data-history-input]")
      .value.split(/\r?\n/)
      .filter((line) => line.trim())
      .map((line) => line.split(",").map((cell) => cell.trim()));
  }

  writeRows(editor, rows) {
    const input = editor.querySelector("[data-history-input]");
    input.value = rows.map((row) => row.join(", ")).join("\n");
    input.dispatchEvent(new Event("input", { bubbles: true }));
    this.renderRows(editor);
  }

  renderRows(editor) {
    const template = editor.querySelector("[data-history-row]");
    const rows = this.rows(editor).map((row, index) => {
      const item = template.content.firstElementChild.cloneNode(true);
      item.dataset.historyIndex = index;
      item.querySelector("[data-history-row-label]").textContent =
        this.rowLabel(editor, row);
      return item;
    });
    editor.querySelector("[data-history-list]").replaceChildren(...rows);
  }

  rowLabel(editor, [first, second, amount]) {
    const field = editor.dataset.historyEditor;
    if (field === "opening_lots") return this.openingLabel(first, second);
    const label = this.movementsValue[first]?.label || this.unavailableValue;
    if (field === "acquisition_dates") return `${label} → ${second}`;
    const source = editor
      .querySelector("[data-history-source]")
      ?.closest('[data-controller~="select"]');
    const sourceLabel = Array.from(
      source?.querySelectorAll('[role="option"]') || [],
    ).find((option) => option.dataset.value === second)?.dataset.filterName;
    const parts = [label, sourceLabel || this.unavailableValue];
    if (amount) parts.push(`${amount} ${this.currencyValue}`);
    return parts.join(" · ");
  }

  openingLabel(date, amount) {
    return this.openingLabelValue
      .replace("__date__", date)
      .replace("__amount__", amount);
  }

  refreshOpeningChoices() {
    const opening = this.element.querySelector(
      '[data-history-editor="opening_lots"]',
    );
    const spending = this.element.querySelector(
      '[data-history-editor="spending_sources"]',
    );
    const template = spending.querySelector("[data-history-source-template]");
    const field = spending.querySelector("[data-history-source]");
    if (!template || !field) return;

    const select = field.closest('[data-controller~="select"]');
    const list = select.querySelector('[role="listbox"]');
    const prefix = `opening-${this.accountValue}-`;
    for (const option of list.querySelectorAll('[role="option"]')) {
      if (option.dataset.value.startsWith(prefix)) option.remove();
    }
    const options = this.rows(opening).map(([date, amount], index) => {
      const option = template.content.firstElementChild.cloneNode(true);
      option.dataset.value = `${prefix}${index + 1}`;
      option.dataset.filterName = this.openingLabel(date, amount);
      option.textContent = option.dataset.filterName;
      return option;
    });
    list.prepend(...options);
    if (field.value.startsWith(prefix)) {
      field.value = "";
      select.querySelector("button").textContent = field.dataset.placeholder;
    }
    this.renderRows(spending);
  }
}
