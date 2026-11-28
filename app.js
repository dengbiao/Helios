(() => {
  const root = document.documentElement;

  // 1. Site Theme Switcher (Dark / Light)
  const themeBtn = document.getElementById("themeToggle");
  const savedTheme = localStorage.getItem("helios-theme");
  if (savedTheme === "light" || savedTheme === "dark") {
    root.setAttribute("data-theme", savedTheme);
  }
  const syncThemeIcon = () => {
    if (themeBtn) themeBtn.textContent = root.getAttribute("data-theme") === "dark" ? "☀️" : "🌙";
  };
  syncThemeIcon();

  themeBtn?.addEventListener("click", () => {
    const next = root.getAttribute("data-theme") === "dark" ? "light" : "dark";
    root.setAttribute("data-theme", next);
    localStorage.setItem("helios-theme", next);
    syncThemeIcon();
  });

  // 2. Scene 0 Studio Dark/Light UI Switcher
  const studioShot = document.getElementById("studioThemeShot");
  document.querySelectorAll(".mini-ui-toggle").forEach((btn) => {
    btn.addEventListener("click", (e) => {
      e.stopPropagation();
      const mode = btn.getAttribute("data-studio-mode");
      document.querySelectorAll(".mini-ui-toggle").forEach((b) => b.classList.toggle("active", b === btn));
      if (studioShot) {
        studioShot.src = mode === "light" ? "./assets/studio-display-light.png" : "./assets/studio-display-dark.png";
      }
    });
  });

  // 3. Cinematic 3D Theater Stage + Ambilight + Auto-Reel Controller
  const scenesData = {
    zh: [
      {
        title: "空间桌面拓扑 + 四维 Bento 检视器",
        desc: "上方直观呈现在线主屏与「息屏待命槽」中的内建屏幕（支持拖拽排布与一键闪烁定位），下方四张卡片同步掌控物理尼特亮度、HiDPI Aa 缩放档位、DDC 输入源盲切以及电子墨水屏灰度模式。",
        chips: ["拖拽空间排屏", "防休眠掉高刷锁", "电子墨水阅读", "一键闪烁定位"]
      },
      {
        title: "原生控制中心级菜单，深浅双色自适应",
        desc: "置顶锚定在菜单栏图标正下方，无横向滚动条：集成实时物理 Nits 组合亮度滑块、120fps 异步 DDC 滑块、松手生效防闪屏的分辨率滑块，以及常驻底部的「内建显示屏」一键点亮开关。",
        chips: ["Dark / Light 双外观", "120fps 异步 DDC", "松手生效防闪屏", "内建屏常驻恢复"]
      },
      {
        title: "极简收起态与零跳转内联子面板",
        desc: "日常办公只需展开 260pt 高的极简卡片；需要切场景或调音时，直接在浮窗内丝滑推入二级面板（支持 ESC 键逐级返回），操作全程不打断当前全屏应用焦点。",
        chips: ["顶边锚定平滑伸缩", "一键软件 KVM", "免驱三段均衡器", "VMM7100 芯片救援"]
      },
      {
        title: "纯软件 4K 虚拟屏幕与零拷贝实时流",
        desc: "无需物理诱骗器即可为无头 Mac mini 或 2K 外接屏创建 16:9 / 3:2 HiDPI 虚拟屏幕；基于 ScreenCaptureKit IOSurface 零拷贝驱动悬浮画中画、提词器水平翻转与 iPad 竖屏随航。",
        chips: ["CGVirtualDisplay", "2K 屏超采样 HiDPI", "分光镜提词器镜像", "iPad 竖屏随航"]
      },
      {
        title: "多屏感知智能规则、灵动岛 OSD 与脚本钩子",
        desc: "将当前屏幕拓扑与亮度存为一键场景快照；自动在接入外接屏时开盖息屏、按物理尼特同步跨屏亮度、进 HDR 电影游戏时自动关夜览防偏色，并联动 MediaMate / Alcove 刘海通知。",
        chips: ["Nits 物理曲线对齐", "HDR 自动关夜览", "灵动岛胶囊 OSD", "Shell 热插拔钩子"]
      },
      {
        title: "硬件寄存器实验室：直探 I2C EDID、DPCD 与内建终端",
        desc: "直接从 Apple Silicon 底层代理节点读取物理显示器 256 字节原始 EDID、DisplayPort HBR2/HBR3 通道速率、VESA DSC 1.2a 压缩参数与 HDMI-CEC 隧道状态，内建可交互 helios > 终端。",
        chips: ["物理 I2C EDID 解码", "DPCD / DSC 报文", "CEC 隧道探测", "交互式 CLI 终端"]
      }
    ],
    en: [
      {
        title: "Spatial Desk Topology & 4-Pillar Bento Inspector",
        desc: "Arrange active monitors and standby clamshell screens visually on top, while controlling physical Nits brightness, HiDPI scaling locks, DDC/CEC input switching, and E-Ink grayscale below.",
        chips: ["Spatial Drag Layout", "Refresh Rate Lock", "Hardware E-Ink Mode", "Visual Screen Flash"]
      },
      {
        title: "Control Center Aesthetics in Dark & Light Aqua",
        desc: "Top-anchored right beneath your menu bar icon with zero horizontal scrollbars: real-time Nits brightness, 120fps coalesced DDC sliders, release-to-commit resolution slider, and 1-click offline built-in screen toggle.",
        chips: ["Dark & Light Aqua", "120fps Async DDC", "Flicker-Free Scaling", "Instant Clamshell Toggle"]
      },
      {
        title: "Compact Pill Mode & Zero-Jump Inline Submenus",
        desc: "Collapse into a sleek mini card for daily focus, or drill smoothly into KVM presets and the driverless 3-band audio equalizer right inside the panel with ESC back navigation.",
        chips: ["Top-Edge Anchored", "1-Click KVM Scenes", "Driverless 3-Band EQ", "VMM7100 Chip Reset"]
      },
      {
        title: "Software 4K Virtual Screens & Zero-Copy PiP Streams",
        desc: "Spawn 16:9 or 3:2 HiDPI CGVirtualDisplay screens without hardware dummy plugs, stream zero-copy IOSurface Picture-in-Picture windows, flip horizontally for teleprompters, and unlock Portrait Sidecar.",
        chips: ["CGVirtualDisplay", "2K HiDPI Supersampling", "Teleprompter Flip", "Portrait iPad Sidecar"]
      },
      {
        title: "Smart Multi-Display Rules, Dynamic Island OSD & Hooks",
        desc: "Auto-disconnect the built-in screen on external monitor plug-in, align cross-display brightness in physical Nits, auto-pause Night Shift in HDR, and trigger custom Shell scripts on wake/connect.",
        chips: ["Physical Nits Sync", "Auto-Disable Night Shift in HDR", "Dynamic Island OSD", "Shell Event Hooks"]
      },
      {
        title: "Hardware Lab: Raw I2C EDID, DPCD AUX & Built-in CLI",
        desc: "Inspect raw 256-byte hardware I2C EDID hex dumps, DisplayPort link rates, VESA DSC 1.2a PPS bitfields, and HDMI-CEC tunneling capabilities alongside an interactive CLI console.",
        chips: ["Hardware I2C EDID", "DPCD & DSC Decoder", "HDMI-CEC Probe", "Interactive CLI"]
      }
    ]
  };

  let currentLang = "zh";
  const cards = Array.from(document.querySelectorAll(".cinema-card"));
  const chapterTabs = Array.from(document.querySelectorAll(".chapter-tab"));
  const reelDots = Array.from(document.querySelectorAll(".reel-dot"));
  const prevBtn = document.getElementById("cinemaPrev");
  const nextBtn = document.getElementById("cinemaNext");
  const playToggle = document.getElementById("reelPlayToggle");
  const playIcon = document.getElementById("reelPlayIcon");
  const theaterDimBtn = document.getElementById("theaterDimBtn");
  const zoomCurrentBtn = document.getElementById("zoomCurrentBtn");
  const stageWrap = document.getElementById("cinemaStageWrap");

  const storyBox = document.getElementById("cinemaStoryBox");
  const storyBadge = document.getElementById("storyBadge");
  const storyTitle = document.getElementById("storyTitle");
  const storyDesc = document.getElementById("storyDesc");
  const storyChips = document.getElementById("storyChips");

  const totalSlides = cards.length;
  let activeIndex = 0;
  let isPlaying = true;
  let isHoverPaused = false;
  let elapsedMs = 0;
  const REEL_DURATION_MS = 6200;
  let lastTick = performance.now();

  const computeCircularOffset = (index, active, count) => {
    let diff = index - active;
    const half = Math.floor(count / 2);
    if (diff > half) diff -= count;
    if (diff < -half) diff += count;
    return Math.max(-2, Math.min(3, diff));
  };

  const renderStoryText = (idx) => {
    const list = scenesData[currentLang] || scenesData.zh;
    const item = list[idx];
    if (!item) return;
    if (storyBadge) storyBadge.textContent = `SCENE 0${idx + 1} / 0${totalSlides}`;
    if (storyTitle) storyTitle.textContent = item.title;
    if (storyDesc) storyDesc.textContent = item.desc;
    if (storyChips) {
      storyChips.innerHTML = item.chips.map((c) => `<span class="meta-chip">${c}</span>`).join("");
    }
  };

  const goToSlide = (idx, resetTimer = true) => {
    activeIndex = ((idx % totalSlides) + totalSlides) % totalSlides;
    if (resetTimer) elapsedMs = 0;

    cards.forEach((card, i) => {
      const pos = computeCircularOffset(i, activeIndex, totalSlides);
      card.setAttribute("data-pos", String(pos));
    });

    const activeCard = cards[activeIndex];
    if (activeCard) {
      const a1 = activeCard.getAttribute("data-aura1") || "#ff7a28";
      const a2 = activeCard.getAttribute("data-aura2") || "#2563eb";
      root.style.setProperty("--aura-1", a1);
      root.style.setProperty("--aura-2", a2);
    }

    chapterTabs.forEach((tab, i) => tab.classList.toggle("active", i === activeIndex));
    reelDots.forEach((dot, i) => {
      dot.classList.toggle("active", i === activeIndex);
      if (i === activeIndex) {
        dot.style.setProperty("--reel-progress", isPlaying ? "8%" : "100%");
      } else {
        dot.style.setProperty("--reel-progress", "0%");
      }
    });

    if (storyBox) {
      storyBox.classList.add("switching");
      setTimeout(() => {
        renderStoryText(activeIndex);
        storyBox.classList.remove("switching");
      }, 150);
    }
  };

  // Click side wing cards directly to glide them to center stage!
  cards.forEach((card, i) => {
    card.addEventListener("click", () => {
      const pos = Number(card.getAttribute("data-pos"));
      if (pos !== 0) {
        goToSlide(i, true);
      }
    });
  });

  chapterTabs.forEach((tab, i) => tab.addEventListener("click", () => goToSlide(i, true)));
  reelDots.forEach((dot, i) => dot.addEventListener("click", () => goToSlide(i, true)));
  prevBtn?.addEventListener("click", () => goToSlide(activeIndex - 1, true));
  nextBtn?.addEventListener("click", () => goToSlide(activeIndex + 1, true));

  // Touch / Pointer Drag & Trackpad Horizontal Swipe Support
  let pointerStartX = null;
  stageWrap?.addEventListener("pointerdown", (e) => {
    pointerStartX = e.clientX;
  });
  stageWrap?.addEventListener("pointerup", (e) => {
    if (pointerStartX === null) return;
    const dx = e.clientX - pointerStartX;
    pointerStartX = null;
    if (Math.abs(dx) > 48) {
      goToSlide(dx < 0 ? activeIndex + 1 : activeIndex - 1, true);
    }
  });

  let wheelLockUntil = 0;
  stageWrap?.addEventListener("wheel", (e) => {
    if (Math.abs(e.deltaX) > Math.abs(e.deltaY) && Math.abs(e.deltaX) > 22) {
      e.preventDefault();
      const now = Date.now();
      if (now < wheelLockUntil) return;
      wheelLockUntil = now + 520;
      goToSlide(e.deltaX > 0 ? activeIndex + 1 : activeIndex - 1, true);
    }
  }, { passive: false });

  stageWrap?.addEventListener("mouseenter", () => { isHoverPaused = true; });
  stageWrap?.addEventListener("mouseleave", () => { isHoverPaused = false; });

  playToggle?.addEventListener("click", () => {
    isPlaying = !isPlaying;
    if (playIcon) playIcon.textContent = isPlaying ? "❚❚" : "▶";
    if (!isPlaying) {
      reelDots[activeIndex]?.style.setProperty("--reel-progress", "100%");
    }
  });

  theaterDimBtn?.addEventListener("click", () => {
    const dimmed = document.body.classList.toggle("theater-dimmed");
    theaterDimBtn.classList.toggle("active", dimmed);
    const label = theaterDimBtn.querySelector("span");
    if (label) {
      label.textContent = dimmed
        ? (currentLang === "en" ? "💡 Lights On" : "💡 开灯恢复")
        : (currentLang === "en" ? "🎬 Lights Off" : "🎬 熄灯观影");
    }
  });

  // Smooth 60fps Auto-Reel Progress Animation
  const tickReel = (now) => {
    const dt = Math.min(100, now - lastTick);
    lastTick = now;
    const lightboxOpen = document.getElementById("lightbox")?.classList.contains("open");

    if (isPlaying && !isHoverPaused && !lightboxOpen) {
      elapsedMs += dt;
      const pct = Math.min(100, (elapsedMs / REEL_DURATION_MS) * 100);
      reelDots[activeIndex]?.style.setProperty("--reel-progress", `${pct.toFixed(1)}%`);
      if (elapsedMs >= REEL_DURATION_MS) {
        goToSlide(activeIndex + 1, true);
      }
    }
    requestAnimationFrame(tickReel);
  };
  requestAnimationFrame(tickReel);

  // 4. Full-Resolution Retina Lightbox
  const lightbox = document.getElementById("lightbox");
  const lightboxImg = document.getElementById("lightboxImg");
  const lightboxCaption = document.getElementById("lightboxCaption");
  const lightboxClose = document.getElementById("lightboxClose");

  const openLightbox = (src, caption) => {
    if (!lightbox || !lightboxImg || !src) return;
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
    img.addEventListener("click", (e) => {
      const parentCard = img.closest(".cinema-card");
      if (parentCard && parentCard.getAttribute("data-pos") !== "0") return;
      e.stopPropagation();
      openLightbox(img.getAttribute("src"), img.getAttribute("data-caption") || img.getAttribute("alt"));
    });
  });

  zoomCurrentBtn?.addEventListener("click", () => {
    const activeCard = cards[activeIndex];
    const primaryImg = activeCard?.querySelector(".hero-elevated, .cinema-studio-img, .zoomable");
    if (primaryImg) {
      openLightbox(primaryImg.getAttribute("src"), primaryImg.getAttribute("data-caption") || primaryImg.getAttribute("alt"));
    }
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
    if (e.key === "Escape" && document.body.classList.contains("theater-dimmed")) {
      theaterDimBtn?.click();
      return;
    }
    if (e.key === "ArrowLeft") goToSlide(activeIndex - 1, true);
    if (e.key === "ArrowRight") goToSlide(activeIndex + 1, true);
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
      "nav.gallery": "Cinema Gallery",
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
      "hero.ctaGallery": "Enter Cinema Showcase ↓",
      "gallery.eyebrow": "CINEMA SHOWCASE",
      "gallery.title": "Six Acts of Native macOS Craftsmanship",
      "gallery.desc": "Click the side wings, swipe horizontally on your trackpad, or press ← / → arrow keys; click the center frame for @2x Retina Lightbox.",
      "g.tab0": "Display Studio",
      "g.tab1": "Dual-Theme Menu",
      "g.tab2": "Compact & Submenus",
      "g.tab3": "Virtual & Streaming",
      "g.tab4": "Smart Automation",
      "g.tab5": "Hardware Lab",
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
    renderStoryText(activeIndex);
    const dimLabel = theaterDimBtn?.querySelector("span");
    if (dimLabel) {
      const dimmed = document.body.classList.contains("theater-dimmed");
      dimLabel.textContent = dimmed
        ? (currentLang === "en" ? "💡 Lights On" : "💡 开灯恢复")
        : (currentLang === "en" ? "🎬 Lights Off" : "🎬 熄灯观影");
    }
  });
})();
