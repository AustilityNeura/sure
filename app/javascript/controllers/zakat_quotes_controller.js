import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = ["date", "market", "frame", "manual", "manualMarket"];
  static values = { url: String };

  dateChanged() {
    this.clearConfirmation();
    this.load();
  }

  marketChanged() {
    this.manualMarketTarget.value = this.marketTarget.value;
    for (const field of ["gold_price", "silver_price", "quote_source"]) {
      const input = this.manualTarget.querySelector(`[name="review[${field}]"]`);
      if (input) input.value = "";
    }
    const currency = this.marketTarget.selectedOptions[0]?.dataset.currency;
    if (currency) {
      this.manualTarget.querySelector('[name="review[quote_currency]"]').value =
        currency;
    }
    this.clearConfirmation();
    this.load();
  }

  load() {
    const market = this.marketTarget.value;
    const date = this.dateTarget.value;
    this.frameTarget.hidden = !market || !date;
    this.frameTarget.querySelector('input[name="review[metal_quote]"]')?.remove();
    if (this.frameTarget.hidden) {
      this.frameTarget.removeAttribute("src");
      return;
    }
    const url = new URL(this.urlValue, window.location.origin);
    url.searchParams.set("market", market);
    url.searchParams.set("date", date);
    this.frameTarget.src = url.toString();
  }

  quoteLoaded() {
    if (!this.frameTarget.querySelector('input[name="review[metal_quote]"]')) {
      this.manualTarget.open = true;
    }
  }

  clearConfirmation() {
    for (const input of this.manualTarget.querySelectorAll('input[type="checkbox"]')) {
      input.checked = false;
    }
  }
}
