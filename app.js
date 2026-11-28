(() => {
  // 1. Site Theme Switcher (Dark / Light)
  const root = document.documentElement;
  const themeBtn = document.getElementById("themeToggle");
  const savedTheme = localStorage.getItem("helios-theme");
  if (savedTheme === "light" || savedTheme === "dark") {
    root.setAttribute("data-theme", savedTheme);
  }

  const syncThemeIcon = () => {
    const cur = root.getAttribute("data-theme");
    if (themeBtn) themeBtn.textContent = cur === "dark" ? "☀️" : "🌙";
  };
  syncThemeIcon();

  themeBtn?.addEventListener("click", () => {
    const next = root.getAttribute("data-theme") === "dark" ? "light" : "dark";
    root.setAttribute("data-theme", next);
    localStorage.setItem("helios-theme", next);
    syncThemeIcon();
  });

  // 2. Hero Stage Dark/Light UI Screenshot Switcher
  const heroStudioImg = document.getElementById("heroStudioImg");
  const heroPopoverImg = document.getElementById("heroPopoverImg");
  const heroModeBtns = document.querySelectorAll(".app-mode-btn");

  heroModeBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      const mode = btn.getAttribute("data-hero-mode");
      heroModeBtns.forEach((b) => b.classList.toggle("active", b === btn));
      if (heroStudioImg && heroPopoverImg) {
        if (mode === "light") {
          heroStudioImg.src = "./assets/studio-display-light.png";
          heroPopoverImg.src = "./assets/menu-compact-light.png";
        } else {
          heroStudioImg.src = "./assets/studio-display-dark.png";
          heroPopoverImg.src = "./assets/menu-compact-dark.png";
        }
      }
    });
  });

  // 3. Interactive 6-Slide Capability Gallery Carousel
  const pills = Array.from(document.querySelectorAll(".gallery-pill"));
  const slides = Array.from(document.querySelectorAll(".gallery-slide"));
  const dots = Array.from(document.querySelectorAll(".g-dot"));
  const prevBtn = document.getElementById("galleryPrev");
  const nextBtn = document.getElementById("galleryNext");
  let activeIndex = 0;

  const showSlide = (idx) => {
    const total = slides.length;
    activeIndex = ((idx % total) + total) % total;
    pills.forEach((p, i) => p.classList.toggle("active", i === activeIndex));
    slides.forEach((s, i) => s.classList.toggle("active", i === activeIndex));
    dots.forEach((d, i) => d.classList.toggle("active", i === activeIndex));
  };

  pills.forEach((pill, i) => pill.addEventListener("click", () => showSlide(i)));
  dots.forEach((dot, i) => dot.addEventListener("click", () => showSlide(i)));
  prevBtn?.addEventListener("click", () => showSlide(activeIndex - 1));
  nextBtn?.addEventListener("click", () => showSlide(activeIndex + 1));

  // 4. Full-Resolution Retina Lightbox
  const lightbox = document.getElementById("lightbox");
  const lightboxImg = document.getElementById("lightboxImg");
  const lightboxCaption = document.getElementById("lightboxCaption");
  const lightboxClose = document.getElementById("lightboxClose");

  const openLightbox = (src, caption) => {
    if (!lightbox || !lightboxImg) return;
    lightboxImg.src = src;
    if (lightboxCaption) lightboxCaption.textContent = caption || "";
    lightbox.classList.add("open");
    lightbox.setAttribute("aria-hidden", "false");
  };

  const closeLightbox = () => {
    if (!lightbox) return;
    lightbox.classList.remove("open");
    lightbox.setAttribute("aria-hidden", "true");
  };

  document.querySelectorAll(".zoomable").forEach((img) => {
    img.addEventListener("click", () => {
      openLightbox(img.getAttribute("src"), img.getAttribute("data-caption") || img.getAttribute("alt"));
    });
  });

  lightboxClose?.addEventListener("click", closeLightbox);
  lightbox?.addEventListener("click", (e) => {
    if (e.target === lightbox) closeLightbox();
  });

  document.addEventListener("keydown", (e) => {
    if (lightbox?.classList.contains("open")) {
      if (e.key === "Escape") closeLightbox();
      return;
    }
    if (e.key === "ArrowLeft") showSlide(activeIndex - 1);
    if (e.key === "ArrowRight") showSlide(activeIndex + 1);
  });

  // 5. One-Click CLI Copy
  const toast = document.getElementById("copyToast");
  let toastTimer = null;
  document.querySelectorAll(".copy-btn").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const cmd = btn.getAttribute("data-copy") || "";
      try {
        await navigator.clipboard.writeText(cmd);
        if (toast) {
          toast.classList.add("visible");
          clearTimeout(toastTimer);
          toastTimer = setTimeout(() => toast.classList.remove("visible"), 1800);
        }
      } catch {}
    });
  });

  // 6. Live GitHub Star Count
  const starEl = document.getElementById("starCount");
  fetch("https://api.github.com/repos/dengbiao/Helios")
    .then((r) => (r.ok ? r.json() : null))
    .then((data) => {
      if (data && typeof data.stargazers_count === "number" && starEl) {
        starEl.textContent = `★ ${data.stargazers_count}`;
      }
    })
    .catch(() => {});

  // 7. Bilingual Switcher (zh-CN <-> EN)
  const dict = {
    en: {
      "nav.gallery": "Gallery",
      "nav.features": "Engine",
      "nav.cli": "CLI & API",
      "nav.compare": "Compare",
      "nav.faq": "FAQ",
      "nav.download": "Download",
      "hero.eyebrow": "Native Apple Silicon M1–M5 · 100% Free & Open Source · Zero Kernel Extensions",
      "hero.title": "Unlock the Full Potential of Your Mac Displays",
      "hero.subtitle": "One-click lid-open clamshell (soft-disconnect built-in screen), flexible HiDPI scaling, virtual screens, DDC & driverless DP-AUX HDMI-CEC, software audio EQ, and 3D LUT color retouching.",
      "hero.ctaDownload": "Download for macOS (v1.0.0)",
      "hero.ctaSource": "Browse Source Code (main)",
      "hero.ctaGallery": "Explore Retina Gallery ↓",
      "hero.stageTitle": "Helios Studio + Compact Menu Overlay (Click any shot for @2x Retina Lightbox)",
      "hero.darkUI": "🌙 Dark UI",
      "hero.lightUI": "☀️ Light UI",
      "gallery.eyebrow": "RETINA GALLERY",
      "gallery.title": "Six Core Workflows, Captured at Native Retina",
      "gallery.desc": "Switch tabs or press ← / → arrow keys to explore the menu bar controls and Helios Studio workspaces.",
      "g.tab0": "01 · Display Studio",
      "g.tab1": "02 · Control Center Menu",
      "g.tab2": "03 · Compact & Submenus",
      "g.tab3": "04 · Virtual & Streaming",
      "g.tab4": "05 · Scenes & Automation",
      "g.tab5": "06 · Hardware Lab",
      "features.title": "16 Native Display & Audio Subsystems",
      "cli.title": "CLI · HTTP · URL Scheme · Shortcuts",
      "compare.title": "Why Helios?",
      "faq.title": "Frequently Asked Questions"
    }
  };

  const zhOriginals = {};
  document.querySelectorAll("[data-i18n]").forEach((el) => {
    zhOriginals[el.getAttribute("data-i18n")] = el.innerHTML;
  });

  const langBtn = document.getElementById("langToggle");
  let currentLang = "zh";
  langBtn?.addEventListener("click", () => {
    currentLang = currentLang === "zh" ? "en" : "zh";
    langBtn.textContent = currentLang === "zh" ? "EN" : "中";
    document.documentElement.lang = currentLang === "zh" ? "zh-CN" : "en";
    document.querySelectorAll("[data-i18n]").forEach((el) => {
      const key = el.getAttribute("data-i18n");
      if (currentLang === "en" && dict.en[key]) {
        el.innerHTML = dict.en[key];
      } else if (zhOriginals[key]) {
        el.innerHTML = zhOriginals[key];
      }
    });
  });
})();
