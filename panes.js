(() => {
  const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
  const visibility = new Map();
  const observer = new IntersectionObserver((entries) => {
    for (const entry of entries) visibility.get(entry.target)?.(entry);
  }, { threshold: [0, .001] });

  function observe(element, update) {
    visibility.set(element, update);
    observer.observe(element);
  }

  const nav = document.querySelector(".nav");
  const hero = document.querySelector("[data-hero]");
  if (nav) {
    const reveal = (visible) => {
      nav.classList.toggle("is-revealed", visible);
      nav.inert = !visible;
    };
    reveal(!hero);
    if (hero) observe(hero, (entry) => reveal(!entry.isIntersecting && entry.boundingClientRect.bottom <= 0));
  }

  document.querySelectorAll("[data-enter]").forEach((element) => {
    element.classList.add("is-enter-pending");
    observe(element, (entry) => {
      if (!entry.isIntersecting) return;
      element.classList.replace("is-enter-pending", "is-entered");
      observer.unobserve(element);
      visibility.delete(element);
    });
  });

  const live = new Map();
  function updateLive(element, inView) {
    const playing = inView && !document.hidden && !reducedMotion.matches &&
      !element.closest("[data-stage][inert], .accordion__fold[inert]");
    if (element.classList.contains("is-live") === playing) return;
    element.classList.toggle("is-live", playing);
    if (element instanceof HTMLVideoElement) {
      if (playing) element.play().catch(() => {});
      else element.pause();
    }
  }

  function refreshLive() {
    live.forEach((inView, element) => updateLive(element, inView));
  }

  document.querySelectorAll("[data-live]").forEach((element) => {
    if (element instanceof HTMLVideoElement) element.pause();
    live.set(element, false);
    observe(element, (entry) => {
      live.set(element, entry.isIntersecting && entry.intersectionRatio > 0);
      updateLive(element, live.get(element));
    });
  });
  document.addEventListener("visibilitychange", refreshLive);
  reducedMotion.addEventListener("change", refreshLive);

  document.querySelectorAll(".accordion").forEach((accordion) => {
    const rows = [...accordion.querySelectorAll("button[aria-expanded][aria-controls]")]
      .map((button) => ({ button, panel: document.getElementById(button.getAttribute("aria-controls")) }))
      .filter(({ panel }) => panel && accordion.contains(panel));
    const stages = accordion.querySelectorAll("[data-stage]");

    function select(active) {
      for (const { button, panel } of rows) {
        button.setAttribute("aria-expanded", String(panel === active));
        panel.inert = panel !== active;
      }
      for (const stage of stages) stage.inert = stage.dataset.stage !== active.id;
      refreshLive();
    }

    if (!rows.length) return;
    select((rows.find(({ button }) => button.getAttribute("aria-expanded") === "true") ?? rows[0]).panel);
    for (const { button, panel } of rows) button.addEventListener("click", () => select(panel));
  });

  document.querySelectorAll(".drum").forEach((drum) => {
    const track = drum.querySelector(".drum__track");
    const items = [...(track?.children ?? [])];
    const current = drum.querySelector("[aria-live]");
    const pause = drum.querySelector("[data-drum-pause]");
    if (items.length < 2 || !current || !pause) return;

    const count = items.length;
    let index = 0;
    let timer;
    let visible = false;
    let hovered = false;
    let paused = false;
    let drag;
    const rank = (item, front) => (item - front + count) % count;

    function show(direction = 0) {
      const previous = index;
      index = (index + direction + count) % count;
      const positions = items.map((item, i) => ({ item, before: rank(i, previous), after: rank(i, index) }));
      if (direction) {
        for (const { item, before, after } of positions) {
          // Recycle a wrapped row just beyond the visible slot before it enters.
          const wrapToFront = direction < 0 && after === 0;
          const wrapToBack = direction > 0 && (before === 4 || (count <= 4 && before === 0));
          if (!wrapToFront && !wrapToBack) continue;
          item.classList.remove("is-moving");
          item.dataset.rank = "";
          item.style.setProperty("--drum-rank", wrapToFront ? -1 : 4);
        }
        track.getBoundingClientRect();
      }
      for (const { item, before, after } of positions) {
        const row = direction > 0 && before === 0 && count > 4 ? -1 : after;
        item.classList.toggle("is-moving", direction !== 0 && (before < 4 || after < 4));
        item.dataset.rank = row;
        item.style.setProperty("--drum-rank", row);
      }
      current.textContent = items[index].textContent.trim();
    }

    function schedule() {
      clearTimeout(timer);
      if (!visible || hovered || paused || document.hidden || reducedMotion.matches) return;
      timer = setTimeout(() => {
        show(1);
        schedule();
      }, 1600);
    }

    function setPaused(value) {
      paused = value;
      pause.textContent = paused ? "Play" : "Pause";
      schedule();
    }

    function resetDrag() {
      drag = undefined;
      drum.classList.remove("is-dragging");
      track.style.removeProperty("--drum-drag");
    }

    drum.classList.add("is-ready");
    show();
    observe(drum, (entry) => {
      visible = entry.isIntersecting && entry.intersectionRatio > 0;
      schedule();
    });
    document.addEventListener("visibilitychange", schedule);
    reducedMotion.addEventListener("change", () => {
      resetDrag();
      if (reducedMotion.matches) {
        index = 0;
        show();
      }
      schedule();
    });

    pause.addEventListener("click", () => setPaused(!paused));
    for (const [selector, direction] of [["[data-drum-prev]", -1], ["[data-drum-next]", 1]]) {
      drum.querySelector(selector)?.addEventListener("click", () => {
        setPaused(true);
        show(direction);
      });
    }
    track.addEventListener("pointerenter", (event) => {
      hovered = event.pointerType === "mouse";
      schedule();
    });
    track.addEventListener("pointerleave", () => {
      hovered = false;
      schedule();
    });
    track.addEventListener("pointerdown", (event) => {
      if (!event.isPrimary || event.button !== 0 || reducedMotion.matches) return;
      setPaused(true);
      drag = { start: event.pointerType === "touch" ? event.clientX : event.clientY, offset: 0 };
      drum.classList.add("is-dragging");
      track.setPointerCapture(event.pointerId);
    });
    track.addEventListener("pointermove", (event) => {
      if (!event.isPrimary || !drag) return;
      const position = event.pointerType === "touch" ? event.clientX : event.clientY;
      drag.offset = position - drag.start;
      const step = items[index].offsetHeight;
      track.style.setProperty("--drum-drag", `${Math.max(-step, Math.min(step, drag.offset))}px`);
    });
    track.addEventListener("pointerup", (event) => {
      if (!event.isPrimary || !drag) return;
      const offset = drag.offset;
      resetDrag();
      if (Math.abs(offset) >= 24) show(offset < 0 ? 1 : -1);
    });
    track.addEventListener("lostpointercapture", resetDrag);
  });
})();
