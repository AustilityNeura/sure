import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = ["panel", "amount"];

  panelTargetConnected(panel) {
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;

    panel.animate(
      [
        { opacity: 0.65, transform: "translateY(0.375rem)" },
        { opacity: 1, transform: "translateY(0)" },
      ],
      { duration: 260, easing: "ease-out" },
    );
  }

  amountTargetConnected(amount) {
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;

    amount.animate(
      [
        { opacity: 0, transform: "translateY(0.5rem)" },
        { opacity: 1, transform: "translateY(0)" },
      ],
      { duration: 330, delay: 110, fill: "backwards", easing: "ease-out" },
    );
  }
}
