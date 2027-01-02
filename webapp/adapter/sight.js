// © 2027 aiaiaiai · aiaiaiai.org
// What is not on the screen is not asked for. An element in a closed tab or below the fold is out of
// sight; it comes into sight when the reader gets to it.
const watched = new WeakMap();
let observer = null;

function look(entries) {
  // Keep the last transition per target before sorting distinct elements by position.
  const latest = new Map(entries.map((entry) => [entry.target, entry]));
  // What comes into sight together is asked for from the top down.
  for (const { target, isIntersecting } of [...latest.values()].sort((a, b) => a.boundingClientRect.top - b.boundingClientRect.top)) {
    const watch = watched.get(target);
    if (!watch || watch.seen === isIntersecting) continue;
    watch.seen = isIntersecting;
    if (isIntersecting) watch.enter();
  }
}

// Calls `enter` each time the element comes into sight. A browser that cannot tell counts as seeing it.
export function onSight(element, enter) {
  const watch = { seen: false, enter };
  if (typeof globalThis.IntersectionObserver !== "function") {
    watch.seen = true;
    enter();
  } else {
    watched.set(element, watch);
    observer ||= new globalThis.IntersectionObserver(look);
    observer.observe(element);
  }
  return {
    seen: () => watch.seen,
    stop() {
      if (watched.delete(element)) observer.unobserve(element);
    }
  };
}

// Calls `enter` the first time only.
export function onFirstSight(element, enter) {
  let sight = null;
  sight = onSight(element, () => {
    sight?.stop();
    enter();
  });
}
