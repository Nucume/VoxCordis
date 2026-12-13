/* Voces Mundi on the phone: your stories and worlds, and playing a story.
 *
 * Loaded before app.js, which hands this its helpers once they exist
 * (window.VoxVoces(api)) and gets back what the rest of the page needs.
 * Everything runs on the PC (lib/features/phone/phone_voces.dart); the
 * story a phone plays is the same one the PC window shows.
 */
window.VoxVoces = function (api) {
  'use strict';

  const { h, $, esc, marked, icon, toast, store, openLayer, closeLayer, when, call, S, render, renderSoon, sheet, tuckOn, stick, scrollChat, grow, growSoon, keepDraft, dropDraft, busyWith, picture } = api;

  Object.assign(api.ICONS, {
    more: '<circle cx="5" cy="12" r="1.6" fill="currentColor"/><circle cx="12" cy="12" r="1.6" fill="currentColor"/><circle cx="19" cy="12" r="1.6" fill="currentColor"/>',
    edit: '<path d="M4 20h4L19 9l-4-4L4 16z"/><path d="M13 7l4 4"/>',
    branch: '<circle cx="6" cy="5" r="2"/><circle cx="6" cy="19" r="2"/><circle cx="18" cy="7" r="2"/><path d="M6 7v10M18 9c0 5-6 4-12 8"/>',
    undo: '<path d="M9 14L4 9l5-5"/><path d="M4 9h10a6 6 0 0 1 0 12h-3"/>',
    save: '<path d="M12 4v11M7 10l5 5 5-5"/><path d="M5 20h14"/>',
  });

  // ------------------------------------------------------------ looks

  function artStyle(art, picRef, el) {
    const cols = (art && art.colors) || ['#8a6bd6', '#3a2a5a', '#1a1030'];
    el.style.backgroundImage = 'linear-gradient(' + ((art && art.angle) || 135) + 'deg, ' + cols.join(', ') + ')';
    if (picRef) {
      picture(picRef, false).then((p) => (el.style.backgroundImage = 'url("' + p.url + '")'), () => {});
    }
    return el;
  }

  function personAv(p, size) {
    const el = h('span.av', { style: size ? { width: size + 'px', height: size + 'px' } : null, title: p.name, 'aria-hidden': 'true' });
    artStyle(p.art, p.picture, el);
    if (!p.picture) el.textContent = (p.name || '?').trim().charAt(0).toUpperCase();
    return el;
  }

  /** A yes-or-no question in a sheet; [yes] runs on the red button. */
  function confirmSheet(title, text, yesLabel, yes) {
    sheet(title, (body, close) => {
      body.append(h('p', { text }));
      body.append(
        h(
          'div.actions',
          null,
          h('button.btn', { type: 'button', onclick: close }, 'Cancel'),
          h('button.btn.danger', {
            type: 'button',
            onclick: async (e) => {
              e.target.disabled = true;
              try {
                await yes();
                close();
              } catch (err) {
                toast(err.message);
                e.target.disabled = false;
              }
            },
          }, yesLabel),
        ),
      );
    });
  }

  /** One line of text to write in a sheet, e.g. a title. */
  function askText(title, opts, done) {
    sheet(title, (body, close) => {
      if (opts.text) body.append(h('p', { text: opts.text }));
      const input = h('input.field', { type: 'text', 'aria-label': opts.label || title, placeholder: opts.placeholder || '', enterkeyhint: 'done' });
      input.value = opts.value || '';
      const go = async (e) => {
        const v = input.value.trim();
        if (!v) return input.focus();
        if (e) e.target.disabled = true;
        try {
          await done(v);
          close();
        } catch (err) {
          toast(err.message);
          if (e) e.target.disabled = false;
        }
      };
      input.addEventListener('keydown', (e) => {
        if (e.key === 'Enter') {
          e.preventDefault();
          go();
        }
      });
      body.append(input);
      body.append(h('div.actions', { style: { marginTop: '14px' } }, h('button.btn', { type: 'button', onclick: close }, 'Cancel'), h('button.btn.go', { type: 'button', onclick: go }, opts.go || 'Save')));
      requestAnimationFrame(() => {
        input.focus();
        input.select();
      });
    });
  }

  // ------------------------------------------------------------ home

  async function loadVoces() {
    try {
      S.voces = await call('voces');
    } catch (e) {
      S.voces = { stories: [], worlds: [], error: e.message };
    }
    if (S.tab === 'voces' && !S.story) renderSoon();
  }

  let find = '';
  S.vocesTab = store('vox.vocesTab') || 'stories';

  function matches(...texts) {
    if (!find) return true;
    const q = find.toLowerCase();
    return texts.some((t) => t && String(t).toLowerCase().includes(q));
  }

  const HOME_TABS = [
    ['stories', 'Stories'],
    ['worlds', 'Worlds'],
    ['characters', 'Characters'],
    ['lorebooks', 'Lorebooks'],
  ];

  function renderVoces() {
    if (pages.length) return renderPage();
    const header = h('header.bar', null, h('h1', { text: 'Voces Mundi' }), S.voces && !S.voces.error ? h('button.pill', { type: 'button', onclick: importSheet }, icon('save'), 'Import') : null);
    const body = h('div.scroll');
    tuckOn(body, 'top');
    const v = S.voces;
    if (!v) {
      body.append(h('div.empty', null, h('div.spinner', { style: { margin: '0 auto' } })));
    } else if (v.error) {
      body.append(h('div.empty', { text: v.error }));
    } else {
      const tab = S.vocesTab || 'stories';
      body.append(
        h(
          'div.find',
          null,
          h(
            'div.seg.home-tabs',
            { role: 'tablist' },
            HOME_TABS.map(([id, label]) => h('button', { type: 'button', role: 'tab', 'aria-selected': tab === id ? 'true' : 'false', 'aria-pressed': tab === id ? 'true' : 'false', onclick: () => { S.vocesTab = id; store('vox.vocesTab', id); render(); } }, label)),
          ),
        ),
      );
      const cards = h('div.cards#voces-cards');
      const count = { stories: v.stories.length, worlds: v.worlds.length, characters: (v.characters || []).length, lorebooks: (v.lorebooks || []).length }[tab];
      if (count > 4) {
        const search = h('input.field.search#voces-find', { type: 'search', placeholder: 'Search', 'aria-label': 'Search ' + tab, enterkeyhint: 'search' });
        search.value = find;
        search.addEventListener('input', () => {
          find = search.value.trim();
          fillHome(cards);
        });
        body.append(h('div.find', null, search));
      }
      fillHome(cards);
      body.append(cards);
    }
    return h('section.screen', { 'aria-label': 'Voces Mundi' }, header, body);
  }

  function addCard(label, onclick) {
    return h('button.card.add-card', { type: 'button', onclick }, icon('plus', 22), h('b', { text: label }));
  }

  function fillHome(cards) {
    const v = S.voces;
    const tab = S.vocesTab || 'stories';
    cards.textContent = '';
    if (tab === 'stories') {
      const stories = v.stories.filter((s) => matches(s.title, s.world, s.player, s.place));
      if (!v.stories.length) cards.append(h('div.empty', { text: 'No stories yet. Pick a world in Worlds to start one.' }));
      else if (!stories.length) cards.append(h('div.empty', { text: 'Nothing matches “' + find + '”.' }));
      for (const s of stories) {
        const card = h(
          'div.card.story-card',
          null,
          h(
            'button.open',
            { type: 'button', 'aria-label': 'Open ' + s.title, onclick: () => openStory(s.id) },
            h('b', { text: s.title }),
            h('span', { text: s.player + ' in ' + s.world + (s.place ? ' · ' + s.place : '') }),
            h('span', { text: s.turns + ' turns · ' + when(s.at) }),
          ),
          h('button.more', { type: 'button', 'aria-label': 'More for ' + s.title, onclick: () => storyCardMenu(s) }, icon('more')),
        );
        cards.append(artStyle(s.art, s.picture, card));
      }
      if (v.worlds.length) {
        cards.append(h('h3', { text: 'Start a story' }));
        for (const w of v.worlds.filter((w) => matches(w.name, w.line))) cards.append(worldCard(w, () => newStory(w.id)));
      }
      return;
    }
    if (tab === 'worlds') {
      const worlds = v.worlds.filter((w) => matches(w.name, w.line, ...(w.tags || [])));
      if (v.worlds.length && !worlds.length) cards.append(h('div.empty', { text: 'Nothing matches “' + find + '”.' }));
      for (const w of worlds) cards.append(worldCard(w, () => openPage({ kind: 'world', id: w.id })));
      cards.append(addCard('New world', () => openEditor('world', '')));
      return;
    }
    if (tab === 'characters') {
      const people = (v.characters || []).filter((c) => matches(c.name, c.line, ...(c.tags || [])));
      const list = h('div.list.people');
      for (const c of people) {
        list.append(
          h('button.item', { type: 'button', onclick: () => openPage({ kind: 'character', id: c.id }) }, personAv(c, 44), h('span.grow', null, h('b', { text: c.name }), h('span', { text: c.line || (c.tags || []).join(' · ') })), h('span.note', { text: c.worlds ? c.worlds + (c.worlds === 1 ? ' world' : ' worlds') : '' })),
        );
      }
      if ((v.characters || []).length && !people.length) cards.append(h('div.empty', { text: 'Nothing matches “' + find + '”.' }));
      cards.append(list);
      cards.append(addCard('New character', () => openEditor('character', '')));
      return;
    }
    const books = (v.lorebooks || []).filter((b) => matches(b.name));
    const list = h('div.list');
    for (const b of books) {
      list.append(h('button.item', { type: 'button', onclick: () => openPage({ kind: 'lorebook', id: b.id }) }, h('span.grow', null, h('b', { text: b.name }), h('span', { text: b.entries + (b.entries === 1 ? ' entry' : ' entries') + (b.worlds ? ' · in ' + b.worlds + (b.worlds === 1 ? ' world' : ' worlds') : '') }))));
    }
    if ((v.lorebooks || []).length && !books.length) cards.append(h('div.empty', { text: 'Nothing matches “' + find + '”.' }));
    cards.append(list);
    cards.append(addCard('New lorebook', newLorebook));
  }

  function worldCard(w, onclick) {
    const card = h(
      'button.card',
      { type: 'button', onclick },
      w.adult ? h('span.badge', { text: '18+' }) : null,
      h('b', { text: w.name }),
      h('span', { text: w.line }),
      h('div.tags', null, (w.tags || []).map((t) => h('em', { text: t })), h('em', { text: w.cast + ' people' })),
    );
    return artStyle(w.art, w.picture, card);
  }

  /** Rename or delete a story from the list. */
  function storyCardMenu(s) {
    sheet(s.title, (body, close) => {
      body.append(
        h(
          'div.list',
          null,
          menuItem('Rename', () => {
            close();
            askText('Rename story', { value: s.title, label: 'Title', go: 'Rename' }, async (title) => {
              await call('voces.rename', { story: s.id, title });
              loadVoces();
            });
          }),
          menuItem('Delete story', () => {
            close();
            confirmSheet('Delete “' + s.title + '”?', 'The whole story goes, for good. The world and characters stay.', 'Delete', async () => {
              await call('voces.delete', { story: s.id });
              toast('Story deleted.');
              loadVoces();
            });
          }, true),
        ),
      );
    });
  }

  function menuItem(label, onclick, danger, extra) {
    return h('button.item' + (danger ? '.danger' : ''), { type: 'button', onclick }, h('span.grow', null, h('b', { text: label }), extra ? h('span', { text: extra }) : null));
  }

  async function newStory(worldId) {
    let info;
    try {
      info = await call('voces.new', { world: worldId });
    } catch (e) {
      return toast(e.message);
    }
    const pick = { player: info.player, cast: new Set(info.cast), opening: info.openings[0] || null, difficulty: 'neutral', title: '' };
    if (!info.difficulties.some((d) => d.id === 'neutral') && info.difficulties[0]) pick.difficulty = info.difficulties[0].id;
    sheet('A new story in ' + info.world.name, (body, close) => {
      const draw = () => {
        body.querySelectorAll('.part').forEach((x) => x.remove());
        const part = h('div.part');
        part.append(h('div.note', { text: 'You play', style: { margin: '6px 0' } }));
        part.append(
          h(
            'div.chips',
            null,
            info.characters.map((c) =>
              h('button.pill' + (pick.player === c.id ? '.on' : ''), { type: 'button', onclick: () => { pick.player = c.id; pick.cast.delete(c.id); draw(); } }, personAv(c, 20), c.name),
            ),
          ),
        );
        const castable = info.characters.filter((c) => info.castIds.includes(c.id) && c.id !== pick.player);
        if (castable.length) {
          part.append(h('div.note', { text: 'Who is there at the start', style: { margin: '14px 0 6px' } }));
          part.append(
            h(
              'div.chips',
              null,
              castable.map((c) =>
                h('button.pill' + (pick.cast.has(c.id) ? '.on' : ''), { type: 'button', onclick: () => { pick.cast.has(c.id) ? pick.cast.delete(c.id) : pick.cast.add(c.id); draw(); } }, personAv(c, 20), c.name),
              ),
            ),
          );
        }
        if (info.openings.length > 1) {
          part.append(h('div.note', { text: 'How it begins', style: { margin: '14px 0 6px' } }));
          part.append(
            h('div.list', null, info.openings.map((o) => h('button.item' + (pick.opening === o ? '.on' : ''), { type: 'button', onclick: () => { pick.opening = o; draw(); } }, h('span.grow', null, h('b', { text: o }))))),
          );
        }
        part.append(h('div.note', { text: 'How hard', style: { margin: '14px 0 6px' } }));
        part.append(h('div.seg', null, info.difficulties.map((d) => h('button', { type: 'button', 'aria-pressed': pick.difficulty === d.id ? 'true' : 'false', onclick: () => { pick.difficulty = d.id; draw(); } }, d.label))));
        const chosen = info.difficulties.find((d) => d.id === pick.difficulty);
        if (chosen) part.append(h('p.note', { text: chosen.blurb, style: { margin: '6px 0 0' } }));
        const title = h('input.field', { type: 'text', placeholder: 'Title (optional)', 'aria-label': 'Title', style: { marginTop: '14px' } });
        title.value = pick.title;
        title.addEventListener('input', () => (pick.title = title.value));
        part.append(title);
        part.append(
          h(
            'div.actions',
            { style: { marginTop: '16px' } },
            h('button.btn', { type: 'button', onclick: close }, 'Cancel'),
            h('button.btn.go', {
              type: 'button',
              disabled: !pick.player,
              onclick: async (e) => {
                e.target.disabled = true;
                try {
                  const r = await call('voces.start', { world: worldId, player: pick.player, cast: [...pick.cast], opening: pick.opening, difficulty: pick.difficulty, title: pick.title }, 120000);
                  close();
                  showStory(r.story);
                } catch (err) {
                  toast(err.message);
                  e.target.disabled = false;
                }
              },
            }, 'Start'),
          ),
        );
        body.append(part);
      };
      draw();
    });
  }

  // ------------------------------------------------------------ a story

  let storyLayer = null;

  function showStory(story) {
    S.story = { id: story.id };
    S.answerer = undefined;
    S.turnTools = null;
    if (!storyLayer) storyLayer = openLayer(leaveStory);
    storyEvent(story, true);
  }

  async function openStory(id) {
    try {
      const r = await call('voces.open', { story: id }, 120000);
      showStory(r.story);
    } catch (e) {
      toast(e.message);
    }
  }

  /** Back after a lost connection: picks the open story up again. */
  function reopen() {
    if (!S.story) return;
    const id = S.story.id;
    call('voces.open', { story: id })
      .then((x) => storyEvent(x.story, true))
      .catch(() => {
        S.story = null;
        if (storyLayer) closeLayer(storyLayer);
      });
  }

  function closeStory() {
    if (storyLayer) return closeLayer(storyLayer);
    leaveStory();
  }

  function leaveStory() {
    storyLayer = null;
    if (!S.story) return;
    call('voces.close').catch(() => {});
    S.story = null;
    turnEls.clear();
    loadVoces();
    render();
  }

  /** The story closed without the phone asking (another companion). */
  function dropStory() {
    if (storyLayer) closeLayer(storyLayer);
    S.story = null;
    S.voces = null;
  }

  function storyEvent(m, fresh) {
    if (!m) return;
    busyWith.story++;
    const st = fresh ? { turns: new Map() } : S.story;
    if (!st) return;
    st.turns = st.turns || new Map();
    for (const t of m.turns || []) st.turns.set(t.id, t);
    for (const k in m) if (k !== 'turns') st[k] = m[k];
    if (!st.busy || st.jumpedIn) st.jumpAsked = false;
    const keep = new Set(st.order || []);
    for (const id of [...st.turns.keys()]) if (!keep.has(id)) st.turns.delete(id);
    S.story = st;
    if (S.answerer && !(st.cast || []).some((p) => p.id === S.answerer && p.here && !p.you)) S.answerer = undefined;
    if (S.tab !== 'voces') return;
    if (fresh || !$('#story-list')) {
      turnEls.clear();
      renderSoon();
    } else updateStory();
  }

  const turnEls = new Map();

  function backdropOn() {
    const v = store('vox.backdrop');
    return v === null ? true : !!v;
  }

  function renderStory() {
    const s = S.story;
    const cast = (s.cast || []).filter((p) => p.here && !p.you);
    const header = h(
      'header.bar',
      null,
      h('button.icon-btn.plain', { type: 'button', 'aria-label': 'Back to Voces Mundi', onclick: closeStory }, icon('back')),
      h('span.titles', null, h('b#story-title', { text: s.title || '' }), h('span#story-place', { text: s.place || s.world || '' })),
      h('button.cast-btn', { type: 'button', 'aria-label': 'Who is here', onclick: castSheet }, cast.slice(0, 3).map((p) => personAv(p, 26)), icon('down', 16)),
      h('button.icon-btn.plain', { type: 'button', 'aria-label': 'More', onclick: storyMenu }, icon('more')),
    );
    const list = h('div.story#story-list', { onclick: onStoryTap });
    const scroller = h('div.scroll#story-scroll', null, list);
    stick(scroller, list);
    const screen = h('section.screen.story-screen', { 'aria-label': s.title || 'Story' }, h('div.backdrop#story-backdrop', { 'aria-hidden': 'true' }), header, scroller, h('div#story-recap'), renderStoryComposer());
    requestAnimationFrame(() => {
      updateStory(true);
      scrollChat(true);
    });
    return screen;
  }

  let backdropRef = null;
  function updateBackdrop() {
    const el = $('#story-backdrop');
    if (!el) return;
    const ref = backdropOn() && S.story ? S.story.backdrop : null;
    if (ref === backdropRef && el.dataset.on === (ref ? '1' : '')) return;
    backdropRef = ref;
    el.dataset.on = ref ? '1' : '';
    if (!ref) {
      el.style.backgroundImage = '';
      el.classList.remove('on');
      return;
    }
    picture(ref, false).then(
      (p) => {
        if (backdropRef !== ref) return;
        el.style.backgroundImage = 'url("' + p.url + '")';
        el.classList.add('on');
      },
      () => {},
    );
  }

  function turnEl(t, s) {
    const roll = t.roll ? h('span.roll', { text: '🎲 ' + t.roll.n + ' · ' + t.roll.outcome }) : null;
    switch (t.kind) {
      case 'scene':
        return h('div.divider', { text: t.text });
      case 'picture':
        return t.picture ? picTileFor(t) : h('div.note', { text: 'This picture is missing.' });
      case 'narrator':
        return h('div.narr', { html: marked(t.text).replace(/\n/g, '<br>') });
      case 'character': {
        const p = (s.cast || []).find((c) => c.id === t.speakerId) || { name: t.speaker };
        return h('div.turn-who', null, personAv(p), h('div.say', null, h('span.nm', { text: t.speaker }), h('span', { html: marked(t.text).replace(/\n/g, '<br>') })));
      }
      default: {
        const label = t.kind === 'act' ? s.player + ' does' : t.kind === 'ask' ? 'You ask the narrator' : s.player;
        return h(
          'div.mine.' + t.kind,
          null,
          h('span.nm', { text: label }),
          roll,
          h('span.txt', { html: (t.kind === 'say' ? marked(t.text) : esc(t.text)).replace(/\n/g, '<br>') }),
        );
      }
    }
  }

  function picTileFor(t) {
    return api.picTile(t.picture, { label: 'Scene picture' });
  }

  /** Tapping a turn shows what can be done with it underneath. */
  function onStoryTap(e) {
    if (e.target.closest('button, a, .turn-tools')) return;
    const el = e.target.closest('[data-turn]');
    const s = S.story;
    if (!el || !s) return;
    const id = Number(el.dataset.turn);
    S.turnTools = S.turnTools === id ? null : id;
    updateStory();
  }

  let toolsEl = null;
  const toolsSig = (s) => [s.canRetry, s.drawing, (s.order || []).length].join('|');

  function turnTools(t, s) {
    const last = lastTold(s);
    const tools = [];
    const tool = (label, ic, fn) => tools.push(h('button.pill', { type: 'button', onclick: fn }, ic ? icon(ic) : null, label));
    if (s.canRetry && last && last.id === t.id) tool('Write it again', 'retry', () => { S.turnTools = null; storyOp('retry'); });
    if (t.kind !== 'picture' && t.kind !== 'scene') tool('Edit', 'edit', () => editTurn(t));
    if (api.canDraw() && t.kind !== 'scene' && t.kind !== 'picture' && !s.drawing) tool('Draw this', 'brush', () => { S.turnTools = null; storyOp('drawScene', { id: t.id }); toast('Drawing this on your PC…'); updateStory(); });
    tool('Branch from here', 'branch', () => branchFrom(t));
    tool('Go back to here', 'undo', () => rewindTo(t));
    return h('div.turn-tools', { role: 'toolbar', 'aria-label': 'This turn' }, tools);
  }

  function lastTold(s) {
    for (let i = (s.order || []).length - 1; i >= 0; i--) {
      const t = s.turns.get(s.order[i]);
      if (t && t.kind !== 'scene' && t.kind !== 'picture') return t;
    }
    return null;
  }

  function editTurn(t) {
    S.turnTools = null;
    sheet('Edit this turn', (body, close) => {
      const area = h('textarea.field', { rows: 8, 'aria-label': 'Turn text' });
      area.value = t.text;
      body.append(area);
      body.append(
        h(
          'div.actions',
          { style: { marginTop: '12px' } },
          h('button.btn', { type: 'button', onclick: close }, 'Cancel'),
          h('button.btn.go', {
            type: 'button',
            onclick: async (e) => {
              const text = area.value.trim();
              if (!text) return area.focus();
              e.target.disabled = true;
              try {
                await call('story.edit', { id: t.id, text });
                close();
              } catch (err) {
                toast(err.message);
                e.target.disabled = false;
              }
            },
          }, 'Save'),
        ),
      );
    });
    updateStory();
  }

  function rewindTo(t) {
    S.turnTools = null;
    updateStory();
    confirmSheet('Go back to here?', 'This turn and everything after it go, for good.', 'Go back', () => call('story.rewind', { id: t.id }));
  }

  function branchFrom(t) {
    S.turnTools = null;
    updateStory();
    const s = S.story;
    askText('Branch from here', { text: 'A new story goes on from this turn, with everything up to it. This one stays as it is.', value: s.title + ' (branch)', label: 'Its title', go: 'Branch' }, async (title) => {
      const r = await call('story.branch', { id: t.id, title });
      toast('“' + r.title + '” is with your stories.');
      // The copy opens in this one's place.
      await call('voces.close');
      const o = await call('voces.open', { story: r.story }, 120000);
      S.answerer = undefined;
      storyEvent(o.story, true);
    });
  }

  function updateStory(fresh) {
    const list = $('#story-list');
    const s = S.story;
    if (!list || !s) return;
    const scroller = $('#story-scroll');
    const nearEnd = !scroller || (!scroller._stick && scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight < 160);
    if (fresh) {
      turnEls.clear();
      list.textContent = '';
    }
    if (!s.ready && !(s.order || []).length) {
      list.textContent = '';
      list.append(h('div.empty', null, h('div.spinner', { style: { margin: '0 auto' } })));
      return;
    }
    const wanted = [];
    for (const id of s.order || []) {
      const t = s.turns.get(id);
      if (!t) continue;
      let entry = turnEls.get(id);
      if (!entry || entry.t !== t) {
        const sig = JSON.stringify([t.text, t.kind, t.speaker, t.picture, t.roll]);
        if (!entry || entry.sig !== sig) {
          const el = turnEl(t, s);
          el.dataset.turn = id;
          if (entry) entry.el.replaceWith(el);
          entry = { el, sig };
          turnEls.set(id, entry);
        }
        entry.t = t;
      }
      const picked = S.turnTools === id;
      if (entry.el.classList.contains('picked') !== picked) entry.el.classList.toggle('picked', picked);
      wanted.push(entry.el);
      if (picked && !s.busy) {
        // Kept while the same turn stays picked, so nothing moves per word.
        if (!toolsEl || toolsEl._for !== id || toolsEl._sig !== toolsSig(s)) {
          toolsEl = turnTools(t, s);
          toolsEl._for = id;
          toolsEl._sig = toolsSig(s);
        }
        wanted.push(toolsEl);
      }
    }
    for (const [id, entry] of turnEls) {
      if (!s.turns.has(id)) {
        entry.el.remove();
        turnEls.delete(id);
      }
    }
    if (S.turnTools != null && !s.turns.has(S.turnTools)) S.turnTools = null;
    // What is being written now.
    if (s.writing) {
      const w = s.writing;
      const live = w.who
        ? h('div.turn-who', null, personAv((s.cast || []).find((c) => c.id === w.who) || { name: w.name || '?' }), h('div.say', null, h('span.nm', { text: w.name || '' }), h('span', { html: marked(w.text).replace(/\n/g, '<br>') }), h('span.caret')))
        : h('div.narr', { html: marked(w.text).replace(/\n/g, '<br>') }, h('span.caret'));
      wanted.push(live);
    } else if (s.busy) {
      wanted.push(h('div.note', { text: (s.writer || 'The narrator') + ' is writing…' }));
    }
    if (s.error) wanted.push(h('div.error', { text: s.error }));
    // Put them in order, moving only what is out of place: emptying the
    // list and filling it again for every word laid the whole story out anew.
    let i = 0;
    for (const el of wanted) {
      if (list.children[i] !== el) list.insertBefore(el, list.children[i] || null);
      i++;
    }
    while (list.children.length > i) list.lastChild.remove();
    const place = $('#story-place');
    const where = s.place || s.world || '';
    if (place && place.textContent !== where) place.textContent = where;
    const title = $('#story-title');
    if (title && title.textContent !== (s.title || '')) title.textContent = s.title || '';
    // The recap above the box, built again only when it changed.
    const recap = $('#story-recap');
    const recapKey = JSON.stringify([s.recap || '', !!s.recapping]);
    if (recap && recap._key !== recapKey) {
      recap._key = recapKey;
      recap.textContent = '';
      if (s.recap || s.recapping) {
        recap.append(
          h(
            'div.recap',
            null,
            h('b', { text: 'So far' }),
            h('div', { text: s.recapping && !s.recap ? 'Writing a recap…' : s.recap }),
            s.recap ? h('div', { style: { textAlign: 'right' } }, h('button.pill', { type: 'button', onclick: () => storyOp('closeRecap') }, 'Close')) : null,
          ),
        );
      }
    }
    const state = $('#story-state');
    if (state) {
      const next = storyState();
      if (state.innerHTML !== next.innerHTML) state.replaceWith(next);
    }
    updateBackdrop();
    if (nearEnd) scrollChat(false);
  }

  function storyOp(op, args) {
    return call('story.' + op, args).catch((e) => toast(e.message));
  }

  function storyState() {
    const s = S.story;
    const row = h('div.center-row#story-state');
    if (s.busy) {
      row.append(h('button.pill', { type: 'button', onclick: () => storyOp('stop') }, icon('stop'), 'Stop'));
      if (s.chain > 0) {
        row.append(h('button.pill' + (s.jumpedIn ? '.on' : ''), { type: 'button', onclick: () => storyOp('jumpIn') }, s.jumpedIn ? 'Your turn next' : 'Jump in'));
      }
    } else if (s.canRetry) {
      row.append(h('button.pill', { type: 'button', onclick: () => storyOp('retry') }, icon('retry'), 'Try again'));
    }
    if (s.drawing) row.append(h('span.note', { text: 'Drawing the scene…' }));
    if (!s.busy) row.append(whoPill());
    return row;
  }

  // ------------------------------------------------- who answers next

  function answererName() {
    const s = S.story;
    if (S.answerer === undefined) return 'the story';
    if (S.answerer === '') return 'Narrator';
    const p = (s.cast || []).find((c) => c.id === S.answerer);
    return p ? p.name : 'the story';
  }

  function whoPill() {
    const on = S.answerer !== undefined;
    return h('button.who' + (on ? '.on' : '') + '#story-who', { type: 'button', 'aria-label': 'Who answers next: ' + answererName(), onclick: whoSheet }, 'Answers next: ' + answererName(), icon('down', 14));
  }

  function whoSheet() {
    const s = S.story;
    sheet('Who answers next', (body, close) => {
      const pick = (id) => {
        S.answerer = id;
        close();
        const state = $('#story-state');
        if (state) state.replaceWith(storyState());
      };
      const row = (label, id, p) => h('button.item' + (S.answerer === id ? '.on' : ''), { type: 'button', onclick: () => pick(id) }, p ? personAv(p, 30) : null, h('span.grow', null, h('b', { text: label })), S.answerer === id ? h('span.tick', { text: '✓' }) : null);
      const here = (s.cast || []).filter((p) => p.here && !p.you);
      body.append(h('div.list', null, row('The story decides', undefined), row('Narrator', ''), here.map((p) => row(p.name, p.id, p))));
      body.append(h('p.note', { text: 'Stays until you change it, or they leave.', style: { marginTop: '10px' } }));
    });
  }

  function answererArgs() {
    return S.answerer === undefined ? {} : { answerer: S.answerer };
  }

  const MODES = [
    ['say', 'Say', 'What do you say?'],
    ['act', 'Do', 'What do you do?'],
    ['ask', 'Ask the narrator', 'Ask for something: “let night fall”'],
  ];

  function renderStoryComposer() {
    const mode = MODES.find((m) => m[0] === S.storyMode) || MODES[0];
    const input = h('textarea#story-input', {
      rows: 1,
      placeholder: mode[2],
      'aria-label': mode[1],
      enterkeyhint: 'send',
      oninput: () => {
        growSoon(input);
        keepDraft('vox.storyDraft', input);
        // Typing while the cast talks on asks for a turn: once, not with
        // every letter.
        const s = S.story;
        if (s.busy && !s.jumpedIn && s.chain > 0 && !s.jumpAsked) {
          s.jumpAsked = true;
          storyOp('jumpIn');
        }
      },
    });
    input.value = store('vox.storyDraft') || '';
    const modes = h(
      'div.modes',
      null,
      MODES.map((m) =>
        h('button.pill' + (S.storyMode === m[0] ? '.on' : ''), { type: 'button', 'aria-pressed': S.storyMode === m[0] ? 'true' : 'false', onclick: () => { S.storyMode = m[0]; const v = input.value; render(); const i = $('#story-input'); if (i) { i.value = v; } } }, m[1]),
      ),
      S.storyMode !== 'ask'
        ? h('button.pill' + (S.roll ? '.on' : ''), { type: 'button', 'aria-pressed': S.roll ? 'true' : 'false', 'aria-label': 'Roll the dice for this turn', title: 'Roll for this turn: a lie, a sneak, a leap', onclick: () => { S.roll = !S.roll; const v = input.value; render(); const i = $('#story-input'); if (i) i.value = v; } }, icon('dice'))
        : null,
    );
    const go = async () => {
      const text = input.value.trim();
      const s = S.story;
      if (!text || !s || s.busy) return;
      try {
        await call('story.send', { kind: S.storyMode, text, roll: S.roll && S.storyMode !== 'ask', ...answererArgs() });
        input.value = '';
        dropDraft('vox.storyDraft');
        S.roll = false;
        grow(input);
      } catch (e) {
        toast(e.message);
      }
    };
    requestAnimationFrame(() => grow(input));
    return h(
      'div.composer',
      null,
      storyState(),
      modes,
      h(
        'div.row',
        null,
        input,
        h('button.round-btn.soft', { type: 'button', 'aria-label': 'Let the story go on', title: 'Let the story go on', onclick: () => storyOp('continue', answererArgs()) }, icon('forward')),
        h('button.round-btn.go', { type: 'button', 'aria-label': 'Send', onclick: go }, icon('send')),
      ),
    );
  }

  // ------------------------------------------------------- story menu

  function storyMenu() {
    const s = S.story;
    const told = (s.order || []).length > 0;
    sheet(s.title || 'Story', (body, close) => {
      const then = (fn) => () => {
        close();
        fn();
      };
      body.append(
        h(
          'div.list',
          null,
          menuItem('Previously on…', then(() => storyOp('recap')), false, 'A short recap of the story so far'),
          menuItem('Notes', then(notesSheet), false, 'What you carry, what is still to do, how people feel'),
          api.canDraw() ? menuItem('Draw the scene', then(() => { storyOp('drawScene'); toast('Drawing the scene on your PC…'); })) : null,
          h(
            'button.item',
            { type: 'button', role: 'switch', 'aria-checked': backdropOn() ? 'true' : 'false', onclick: () => { store('vox.backdrop', !backdropOn()); close(); updateBackdrop(); } },
            h('span.grow', null, h('b', { text: 'Picture behind the story' }), h('span', { text: 'The latest scene picture, else the world’s' })),
            h('span.switch' + (backdropOn() ? '.on' : '')),
          ),
          told ? menuItem('Branch from here', then(() => { const t = lastTold(s) || s.turns.get(s.order[s.order.length - 1]); if (t) branchFrom(t); }), false, 'A new story that goes on from the last turn') : null,
          told ? menuItem('Export story', then(exportSheet), false, 'A web page with its pictures, or Markdown') : null,
          menuItem('Update from the world', then(updateSheet), false, 'Take in what changed in the world since this story began'),
          menuItem('Rename story', then(() => askText('Rename story', { value: s.title, label: 'Title', go: 'Rename' }, (title) => call('story.rename', { title })))),
          menuItem('Delete story', then(() => confirmSheet('Delete “' + s.title + '”?', 'The whole story goes, for good. The world and characters stay.', 'Delete', async () => {
            await call('story.delete');
            toast('Story deleted.');
            S.story = null;
            if (storyLayer) closeLayer(storyLayer);
            loadVoces();
          })), true),
        ),
      );
    });
  }

  function exportSheet() {
    sheet('Export story', (body, close) => {
      const go = (format) => async (e) => {
        e.currentTarget.disabled = true;
        try {
          const r = await call('story.export', { format }, 120000);
          close();
          await saveFile(r);
        } catch (err) {
          toast(err.message);
          e.currentTarget.disabled = false;
        }
      };
      body.append(
        h(
          'div.list',
          null,
          menuItem('Web page', go('html'), false, 'One file with the pictures inside'),
          menuItem('Markdown', go('md'), false, 'Plain text, without pictures'),
        ),
      );
    });
  }

  /** Hands a file from the PC to the phone: the share sheet where there
   *  is one (Save to Files on an iPhone), else a download. */
  async function saveFile(r) {
    const bin = atob(r.data);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    const blob = new Blob([bytes], { type: r.mime });
    try {
      const file = new File([blob], r.name, { type: r.mime });
      if (navigator.canShare && navigator.canShare({ files: [file] })) {
        await navigator.share({ files: [file], title: r.name });
        return;
      }
    } catch (e) {
      if (e && e.name === 'AbortError') return;
    }
    const url = URL.createObjectURL(blob);
    const a = h('a', { href: url, download: r.name, style: { display: 'none' } });
    document.body.append(a);
    a.click();
    setTimeout(() => {
      a.remove();
      URL.revokeObjectURL(url);
    }, 4000);
  }

  async function updateSheet() {
    let u;
    try {
      u = await call('story.update');
    } catch (e) {
      return toast(e.message);
    }
    if (u.none) return toast(u.none);
    const pick = { world: !!u.world, lorebooks: new Set(u.lorebooks.map((b) => b.id)), cast: new Set(u.cast.filter((c) => c.on).map((c) => c.id)) };
    sheet('Update from the world', (body, close) => {
      body.append(h('p', { text: 'Tick what to take into this story. The story uses it from the next turn.' }));
      const tick = (on, label, change, flip) =>
        h('button.item' + (on ? '.on' : ''), { type: 'button', role: 'checkbox', 'aria-checked': on ? 'true' : 'false', onclick: (e) => { flip(); const b = e.currentTarget; const now = b.getAttribute('aria-checked') !== 'true'; b.setAttribute('aria-checked', now ? 'true' : 'false'); b.classList.toggle('on', now); b.querySelector('.box').textContent = now ? '✓' : ''; } },
          h('span.box', { text: on ? '✓' : '' }),
          h('span.grow', null, h('b', { text: label })),
          change ? h('span.change', { text: change }) : null,
        );
      const list = h('div.list');
      if (u.world) list.append(tick(pick.world, 'The world itself', 'Changed', () => (pick.world = !pick.world)));
      if (u.lorebooks.length) {
        list.append(h('div.note', { text: 'Lorebooks', style: { margin: '10px 0 2px' } }));
        for (const b of u.lorebooks) list.append(tick(pick.lorebooks.has(b.id), b.name, b.change, () => (pick.lorebooks.has(b.id) ? pick.lorebooks.delete(b.id) : pick.lorebooks.add(b.id))));
      }
      if (u.cast.length) {
        list.append(h('div.note', { text: 'People', style: { margin: '10px 0 2px' } }));
        for (const c of u.cast) list.append(tick(pick.cast.has(c.id), c.name, c.change, () => (pick.cast.has(c.id) ? pick.cast.delete(c.id) : pick.cast.add(c.id))));
        list.append(h('p.note', { text: 'People already in the story are left unticked: their story copy may have grown while playing.', style: { margin: '6px 0 0' } }));
      }
      body.append(list);
      body.append(
        h(
          'div.actions',
          { style: { marginTop: '14px' } },
          h('button.btn', { type: 'button', onclick: close }, 'Cancel'),
          h('button.btn.go', {
            type: 'button',
            onclick: async (e) => {
              e.target.disabled = true;
              try {
                await call('story.applyUpdate', { world: pick.world, lorebooks: [...pick.lorebooks], cast: [...pick.cast] });
                close();
                toast('Updated. The story uses the new world from the next turn.');
              } catch (err) {
                toast(err.message);
                e.target.disabled = false;
              }
            },
          }, 'Update'),
        ),
      );
    });
  }

  // ------------------------------------------------------------ notes

  function notesSheet() {
    sheet('Notes', (body, close) => {
      const draw = () => {
        body.querySelectorAll('.part').forEach((x) => x.remove());
        const st = S.story;
        const n = st.notes || { items: [], quests: [], feelings: {} };
        const part = h('div.part');
        const feelings = Object.entries(n.feelings || {}).map(([k, v]) => k + ': ' + v);
        const groups = [['Carrying', n.items || []], ['Still to do', n.quests || []], ['How people feel', feelings]].filter((g) => g[1].length);
        if (!groups.length) part.append(h('p', { text: 'What you carry, what is still to do and how people feel about you. The narrator fills these in every few turns.' }));
        for (const [label, lines] of groups) {
          part.append(h('div.note', { text: label, style: { margin: '10px 0 4px' } }));
          part.append(h('ul.notes', null, lines.map((l) => h('li', { text: l }))));
        }
        part.append(
          h(
            'div.actions',
            { style: { marginTop: '16px' } },
            h('button.btn', { type: 'button', disabled: st.notesBusy || st.busy, onclick: async () => { await storyOp('notesNow'); toast('Updating the notes from the story…'); close(); } }, st.notesBusy ? 'Updating…' : 'Update now'),
            h('button.btn.go', { type: 'button', onclick: () => { close(); editNotes(); } }, 'Edit'),
          ),
        );
        body.append(part);
      };
      draw();
    });
  }

  function editNotes() {
    const n = S.story.notes || { items: [], quests: [], feelings: {} };
    sheet('Edit notes', (body, close) => {
      const field = (label, hint, value) => {
        const area = h('textarea.field', { rows: 4, placeholder: hint, 'aria-label': label });
        area.value = value;
        body.append(h('div.note', { text: label, style: { margin: '10px 0 4px' } }), area);
        return area;
      };
      const items = field('Carrying', 'One thing per line', (n.items || []).join('\n'));
      const quests = field('Still to do', 'One goal or promise per line', (n.quests || []).join('\n'));
      const feelings = field('How people feel', 'Mira: wary, but warming', Object.entries(n.feelings || {}).map(([k, v]) => k + ': ' + v).join('\n'));
      body.append(
        h(
          'div.actions',
          { style: { marginTop: '14px' } },
          h('button.btn', { type: 'button', onclick: close }, 'Cancel'),
          h('button.btn.go', {
            type: 'button',
            onclick: async (e) => {
              e.target.disabled = true;
              try {
                await call('story.notes', { items: items.value, quests: quests.value, feelings: feelings.value });
                close();
              } catch (err) {
                toast(err.message);
                e.target.disabled = false;
              }
            },
          }, 'Save'),
        ),
      );
    });
  }

  // ------------------------------------------------------- who's here

  /** Someone in the story: who answers next, keeping them for other worlds. */
  function personSheet(p, closeCast) {
    sheet(p.name, (body, close) => {
      body.append(
        h(
          'div.list',
          null,
          p.here
            ? menuItem(S.answerer === p.id ? 'Let the story decide who answers' : p.name + ' answers next', () => {
                S.answerer = S.answerer === p.id ? undefined : p.id;
                close();
                closeCast();
                const state = $('#story-state');
                if (state) state.replaceWith(storyState());
              }, false, 'Stays until you change it, or they leave')
            : null,
          menuItem('Save to Characters', async () => {
            close();
            try {
              const r = await call('story.save', { id: p.id });
              toast(r.name + ' is in your Characters now.');
            } catch (e) {
              toast(e.message);
            }
          }, false, 'A copy of them as they are in this story, for other worlds'),
        ),
      );
    });
  }

  function castSheet() {
    const s = S.story;
    sheet('Who is here', (body, close) => {
      const draw = () => {
        body.querySelectorAll('.part').forEach((x) => x.remove());
        const st = S.story;
        const part = h('div.part');
        const here = (st.cast || []).filter((p) => p.here);
        const away = (st.cast || []).filter((p) => !p.here);
        // Their name opens what else can be done with them.
        const who = (p, line) => h('button.grow.who-btn', { type: 'button', 'aria-label': 'More about ' + p.name, onclick: () => personSheet(p, close) }, h('b', { text: p.name }), line ? h('span', { text: line }) : null);
        const list = h('div.list');
        for (const p of here) {
          list.append(
            h(
              'div.item',
              null,
              personAv(p, 36),
              p.you ? h('span.grow', null, h('b', { text: p.name }), h('span', { text: 'You' })) : who(p, (p.pinned ? 'Pinned: stays here' : 'Here') + (p.guest ? ' · guest from another world' : '')),
              p.you
                ? null
                : h('button.pill' + (p.pinned ? '.on' : ''), { type: 'button', 'aria-label': (p.pinned ? 'Unpin ' : 'Pin ') + p.name, onclick: async () => { await storyOp('pin', { id: p.id, on: !p.pinned }); p.pinned = !p.pinned; draw(); } }, icon('pin')),
              p.you ? null : h('button.pill', { type: 'button', disabled: st.busy, onclick: async () => { await storyOp('sendAway', { id: p.id }); close(); } }, 'Send away'),
            ),
          );
        }
        part.append(list);
        if (away.length) {
          part.append(h('div.note', { text: 'Not here', style: { margin: '12px 0 4px' } }));
          const l2 = h('div.list');
          for (const p of away) {
            l2.append(
              h(
                'div.item',
                null,
                personAv(p, 36),
                who(p),
                h('button.pill', { type: 'button', disabled: st.busy, onclick: async () => { await storyOp('bringIn', { id: p.id }); close(); } }, icon('plus', 14), 'Bring in'),
              ),
            );
          }
          part.append(l2);
        }
        const guests = st.guestsOpen ? st.guests || [] : [];
        if (guests.length) {
          part.append(h('div.note', { text: 'From other worlds', style: { margin: '12px 0 4px' } }));
          const l3 = h('div.list');
          for (const p of guests) {
            l3.append(
              h(
                'div.item',
                null,
                personAv(p, 36),
                h('span.grow', null, h('b', { text: p.name })),
                h('button.pill', { type: 'button', disabled: st.busy, onclick: async () => { await storyOp('invite', { id: p.id }); close(); } }, icon('plus', 14), 'Bring in'),
              ),
            );
          }
          part.append(l3);
        }
        const extras = st.extras || [];
        if (extras.length) {
          part.append(h('div.note', { text: 'Met along the way', style: { margin: '12px 0 4px' } }));
          const l4 = h('div.list');
          for (const x of extras) {
            l4.append(
              h(
                'div.item',
                null,
                h('span.grow', null, h('b', { text: x.name }), x.line ? h('span', { text: x.line }) : null),
                x.writing
                  ? h('span.note', { text: 'Writing a sheet…' })
                  : h('button.pill', { type: 'button', 'aria-label': 'Keep ' + x.name, title: 'Keep them: write a sheet, and they speak for themselves', onclick: async () => { await storyOp('keep', { name: x.name }); x.writing = true; draw(); } }, icon('plus', 14), 'Keep'),
              ),
            );
          }
          part.append(l4);
          part.append(h('p.note', { text: 'People the narrator brought in. Those who keep coming up, or whom you talk to, get a sheet of their own.', style: { margin: '6px 0 0' } }));
        }
        part.append(h('div.note', { text: 'Comings and goings', style: { margin: '16px 0 6px' } }));
        part.append(
          h(
            'div.seg',
            null,
            [['calm', 'Calm'], ['normal', 'Normal'], ['busy', 'Busy']].map(([id, label]) =>
              h('button', { type: 'button', 'aria-pressed': st.liveliness === id ? 'true' : 'false', onclick: async () => { await storyOp('liveliness', { value: id }); st.liveliness = id; draw(); } }, label),
            ),
          ),
        );
        part.append(h('div.note', { text: 'Guests from other worlds', style: { margin: '14px 0 6px' } }));
        part.append(
          h(
            'div.seg',
            null,
            [[false, 'Off'], [true, 'On']].map(([on, label]) =>
              h('button', { type: 'button', 'aria-pressed': !!st.guestsOpen === on ? 'true' : 'false', onclick: async () => { await storyOp('guests', { on }); st.guestsOpen = on; draw(); } }, label),
            ),
          ),
        );
        part.append(h('div.note', { text: 'Replies in a row', style: { margin: '14px 0 6px' } }));
        part.append(
          h(
            'div.seg',
            null,
            [0, 1, 2, 3, 4].map((n) =>
              h('button', { type: 'button', 'aria-pressed': st.chain === n ? 'true' : 'false', onclick: async () => { await storyOp('chain', { value: n }); st.chain = n; draw(); } }, n === 0 ? 'Off' : String(n)),
            ),
          ),
        );
        part.append(
          h(
            'div.actions',
            { style: { marginTop: '18px', justifyContent: 'stretch' } },
            h('button.btn', { type: 'button', style: { flex: '1' }, onclick: () => { close(); notesSheet(); } }, 'Notes'),
            h('button.btn', { type: 'button', style: { flex: '1' }, disabled: st.recapping, onclick: () => { storyOp('recap'); close(); } }, 'Recap so far'),
            api.canDraw() ? h('button.btn', { type: 'button', style: { flex: '1' }, disabled: st.drawing, onclick: () => { storyOp('drawScene'); close(); toast('Drawing the scene on your PC…'); } }, 'Draw the scene') : null,
          ),
        );
        body.append(part);
      };
      draw();
    });
    return s;
  }

  // ======================================================= the library
  //
  // Pages over the Voces Mundi home: a world, a character or a lorebook,
  // and the editors for worlds and characters. Each is a layer, so "back"
  // closes it; an editor left that way keeps a draft, as on the PC.

  const pages = [];

  function topPage() {
    return pages[pages.length - 1];
  }

  function openPage(page) {
    pages.push(page);
    page.layer = openLayer(() => {
      const i = pages.indexOf(page);
      if (i >= 0) pages.splice(i, 1);
      if (page.onLeave) page.onLeave();
      if (!pages.length) loadVoces();
      render();
    });
    if (page.load) page.load().then(() => topPage() === page && render());
    else loadPage(page);
    render();
  }

  function closePage(page) {
    if (page && page.layer) closeLayer(page.layer);
  }

  async function loadPage(page) {
    page.info = null;
    page.error = null;
    try {
      page.info = await call('voces.' + page.kind, { id: page.id || '' });
    } catch (e) {
      page.error = e.message;
    }
    if (topPage() === page) renderSoon();
  }

  /** Back to the page under, read again (after a save or delete). */
  function backAndReload(page) {
    page.onLeave = null;
    closePage(page);
    const under = topPage();
    if (under && under.kind) loadPage(under);
    loadVoces();
  }

  function renderPage() {
    const page = topPage();
    if (page.kind === 'edit') return renderEditor(page);
    if (page.kind === 'backstory') {
      const header = h('header.bar', null, h('button.icon-btn.plain', { type: 'button', 'aria-label': 'Back', onclick: () => closePage(page) }, icon('back')), h('span.titles', null, h('b', { text: 'A backstory from text' })));
      const body = h('div.scroll.page.editor');
      page.asked = page.asked || 0;
      backstoryPage(page, body, header);
      return h('section.screen.page-screen', { 'aria-label': 'A backstory from text' }, header, body);
    }
    const header = h(
      'header.bar',
      null,
      h('button.icon-btn.plain', { type: 'button', 'aria-label': 'Back', onclick: () => closePage(page) }, icon('back')),
      h('span.titles', null, h('b', { text: pageTitle(page) })),
    );
    const body = h('div.scroll.page');
    if (page.error) body.append(h('div.empty', { text: page.error }));
    else if (!page.info) body.append(h('div.empty', null, h('div.spinner', { style: { margin: '0 auto' } })));
    else if (page.kind === 'world') worldPage(page, body, header);
    else if (page.kind === 'character') characterPage(page, body, header);
    else if (page.kind === 'lorebook') lorebookPage(page, body, header);
    return h('section.screen.page-screen', { 'aria-label': pageTitle(page) }, header, body);
  }

  function pageTitle(page) {
    const i = page.info;
    if (page.kind === 'world') return i && i.world ? i.world.name : 'World';
    if (page.kind === 'character') return i && i.character ? i.character.name : 'Character';
    if (page.kind === 'lorebook') return i && i.lorebook ? i.lorebook.name : 'Lorebook';
    return '';
  }

  function headerButton(label, onclick, cls) {
    return h('button.pill' + (cls || ''), { type: 'button', onclick }, label);
  }

  function hero(art, picRef, title, sub, badge) {
    const el = h('div.hero', null, badge ? h('span.badge', { text: badge }) : null, h('b', { text: title }), sub ? h('span', { text: sub }) : null);
    return artStyle(art, picRef, el);
  }

  function section(label, ...kids) {
    return h('section.part-view', null, h('h3', { text: label }), ...kids);
  }

  function para(text) {
    return h('div.prose', { html: marked(text || '').replace(/\n/g, '<br>') });
  }

  // ------------------------------------------------------------ a world

  function worldPage(page, body, header) {
    const i = page.info;
    const w = i.world;
    header.append(headerButton('Edit', () => openEditor('world', w.id)));
    const people = new Map(i.characters.map((c) => [c.id, c]));
    body.append(hero(i.art, i.picture, w.name, w.line, w.adult ? '18+' : null));
    body.append(h('div.actions.wide-actions', null, h('button.btn.go', { type: 'button', onclick: () => newStory(w.id) }, 'Start a story')));
    if ((w.tags || []).length) body.append(h('div.chips.tag-chips', null, w.tags.map((t, k) => h('span.pill' + (k === 0 ? '.on' : ''), { text: (k === 0 ? '★ ' : '') + t, title: i.tags.means[t] || '' }))));
    if (w.setting) body.append(section('Setting and tone', para(w.setting)));
    const cast = (w.cast || []).map((id) => people.get(id)).filter(Boolean);
    if (cast.length) body.append(section('Cast', h('div.list', null, cast.map((c) => h('button.item', { type: 'button', onclick: () => openPage({ kind: 'character', id: c.id }) }, personAv(c, 36), h('span.grow', null, h('b', { text: c.name }), h('span', { text: c.line })))))));
    const books = new Map(i.lorebooks.map((b) => [b.id, b]));
    const used = (w.lorebooks || []).map((id) => books.get(id)).filter(Boolean);
    if (used.length) body.append(section('Lorebooks', h('div.list', null, used.map((b) => h('button.item', { type: 'button', onclick: () => openPage({ kind: 'lorebook', id: b.id }) }, h('span.grow', null, h('b', { text: b.name }), h('span', { text: b.entries + ' entries' })))))));
    if ((w.openings || []).length) body.append(section('Openings', h('div.list', null, w.openings.map((o) => h('div.item', null, h('span.grow', null, h('b', { text: o.title || 'Opening' }), h('span', { text: o.text })))))));
    if (i.stories.length) body.append(section('Your stories here', h('div.list', null, i.stories.map((s) => h('button.item', { type: 'button', onclick: () => openStory(s.id) }, h('span.grow', null, h('b', { text: s.title }), h('span', { text: s.player + ' · ' + s.turns + ' turns · ' + when(s.at) })))))));
    body.append(
      h(
        'div.actions.wide-actions',
        null,
        h('button.btn.danger-text', {
          type: 'button',
          onclick: () => confirmSheet('Delete ' + w.name + '?', 'The world goes, with its picture. Its characters and lorebooks stay in your library, and stories already started keep their own copy.', 'Delete', async () => {
            await call('voces.world.delete', { id: w.id });
            toast(w.name + ' is deleted.');
            backAndReload(page);
          }),
        }, 'Delete world'),
      ),
    );
  }

  // ------------------------------------------------------- a character

  function characterPage(page, body, header) {
    const i = page.info;
    const c = i.character;
    header.append(headerButton('Edit', () => openEditor('character', c.id)));
    body.append(hero(i.art, i.picture, c.name, [c.pronouns, c.line].filter(Boolean).join(' · ')));
    if ((c.tags || []).length) body.append(h('div.chips.tag-chips', null, c.tags.map((t) => h('span.pill', { text: t }))));
    for (const sec of c.sections || []) if (sec.text) body.append(section(sec.heading || 'Notes', para(sec.text)));
    if ((c.looksTags || []).length) body.append(section('Picture tags', h('p.note', { text: c.looksTags.join(', ') })));
    if (i.worlds.length) body.append(section('In worlds', h('div.list', null, i.worlds.map((w) => h('button.item', { type: 'button', onclick: () => openPage({ kind: 'world', id: w.id }) }, h('span.grow', null, h('b', { text: w.name })))))));
    if (i.stories.length) body.append(section('In your stories', h('div.list', null, i.stories.map((s) => h('button.item', { type: 'button', onclick: () => openStory(s.id) }, h('span.grow', null, h('b', { text: s.title }), h('span', { text: s.how })))))));
    body.append(h('p.note', { text: c.visits === false ? 'Stays in their own worlds.' : 'Can turn up in other worlds that let guests in.', style: { margin: '8px 16px' } }));
    body.append(
      h(
        'div.actions.wide-actions',
        null,
        h('button.btn.danger-text', {
          type: 'button',
          onclick: () => confirmSheet('Delete ' + c.name + '?', 'They leave your library and every world. Stories already started keep their own copy.', 'Delete', async () => {
            await call('voces.character.delete', { id: c.id });
            toast(c.name + ' is deleted.');
            backAndReload(page);
          }),
        }, 'Delete character'),
      ),
    );
  }

  // ------------------------------------------------------- a lorebook

  function newLorebook() {
    askText('New lorebook', { label: 'Its name', placeholder: 'e.g. Harbour lore', go: 'Make it' }, async (name) => {
      const r = await call('voces.lorebook.save', { item: { name, entries: [] } });
      loadVoces();
      openPage({ kind: 'lorebook', id: r.id });
    });
  }

  async function saveBook(page, book) {
    await call('voces.lorebook.save', { item: book });
    await loadPage(page);
  }

  function lorebookPage(page, body, header) {
    const book = page.info.lorebook;
    header.append(headerButton('Rename', () => askText('Rename lorebook', { value: book.name, label: 'Its name', go: 'Rename' }, (name) => saveBook(page, Object.assign({}, book, { name })))));
    const tryIt = h('input.field.search', { type: 'search', placeholder: 'Try it: type a line from a story', 'aria-label': 'Try it: type a line from a story', value: page.tryLine || '' });
    const list = h('div.list.entries');
    const draw = async () => {
      let hits = [];
      if ((page.tryLine || '').trim().length >= 3) {
        try {
          hits = (await call('voces.lore.try', { line: page.tryLine, entries: book.entries })).hits;
        } catch (e) {
          hits = [];
        }
      }
      list.textContent = '';
      book.entries.forEach((e, k) => {
        const lit = hits.includes(k);
        list.append(
          h(
            'button.item.entry' + (lit ? '.on' : '') + (e.enabled === false ? '.off' : ''),
            { type: 'button', onclick: () => entrySheet(page, book, k) },
            h('span.grow', null, h('b', { text: e.title || (e.keys || []).join(', ') || 'Entry' }), h('span', { text: e.always ? 'Always on' : (e.keys || []).join(', ') || 'No key words' })),
            lit ? h('span.tick', { text: '✓' }) : e.enabled === false ? h('span.note', { text: 'Off' }) : null,
          ),
        );
      });
      if (!book.entries.length) list.append(h('div.empty', { text: 'No entries yet.' }));
    };
    let timer = null;
    tryIt.addEventListener('input', () => {
      page.tryLine = tryIt.value;
      clearTimeout(timer);
      timer = setTimeout(draw, 300);
    });
    body.append(h('div.find', null, tryIt));
    body.append(h('div.cards', null, list, addCard('New entry', () => entrySheet(page, book, -1))));
    if (page.info.worlds.length) body.append(section('Used in', h('p.note', { text: page.info.worlds.map((w) => w.name).join(', ') })));
    body.append(
      h(
        'div.actions.wide-actions',
        null,
        h('button.btn.danger-text', {
          type: 'button',
          onclick: () => confirmSheet('Delete ' + book.name + '?', (book.entries.length ? 'Its ' + book.entries.length + (book.entries.length === 1 ? ' entry goes' : ' entries go') + ' too, and worlds' : 'Worlds') + ' using it lose it. Stories already started keep their own copy.', 'Delete', async () => {
            await call('voces.lorebook.delete', { id: book.id });
            toast(book.name + ' is deleted.');
            backAndReload(page);
          }),
        }, 'Delete lorebook'),
      ),
    );
    draw();
  }

  function entrySheet(page, book, k) {
    const e = k >= 0 ? book.entries[k] : { title: '', keys: [], text: '', always: false, enabled: true };
    sheet(k >= 0 ? 'Edit entry' : 'New entry', (body, close) => {
      const title = h('input.field', { type: 'text', placeholder: 'Title', 'aria-label': 'Title' });
      title.value = e.title || '';
      const keys = h('input.field', { type: 'text', placeholder: 'Key words, with commas', 'aria-label': 'Key words' });
      keys.value = (e.keys || []).join(', ');
      const text = h('textarea.field', { rows: 7, placeholder: 'What the narrator should know', 'aria-label': 'Text' });
      text.value = e.text || '';
      const flags = { always: !!e.always, enabled: e.enabled !== false };
      const sw = (label, key, sub) => {
        const b = h('button.item', { type: 'button', role: 'switch', 'aria-checked': flags[key] ? 'true' : 'false', onclick: () => { flags[key] = !flags[key]; b.setAttribute('aria-checked', flags[key] ? 'true' : 'false'); b.querySelector('.switch').classList.toggle('on', flags[key]); } }, h('span.grow', null, h('b', { text: label }), h('span', { text: sub })), h('span.switch' + (flags[key] ? '.on' : '')));
        return b;
      };
      body.append(title, h('div', { style: { height: '8px' } }), keys, h('div', { style: { height: '8px' } }), text);
      body.append(h('div.list', { style: { marginTop: '8px' } }, sw('Always on', 'always', 'In every turn, key words or not'), sw('Switched on', 'enabled', 'Off leaves it out without deleting it')));
      const save = async (entries) => {
        await saveBook(page, Object.assign({}, book, { entries }));
        close();
      };
      body.append(
        h(
          'div.actions',
          { style: { marginTop: '12px' } },
          k >= 0 ? h('button.btn.danger-text', { type: 'button', style: { marginRight: 'auto' }, onclick: () => save(book.entries.filter((_, n) => n !== k)).catch((err) => toast(err.message)) }, 'Delete') : null,
          h('button.btn', { type: 'button', onclick: close }, 'Cancel'),
          h('button.btn.go', {
            type: 'button',
            onclick: async (ev) => {
              const entry = { title: title.value.trim(), keys: keys.value.split(',').map((x) => x.trim()).filter(Boolean), text: text.value, always: flags.always, enabled: flags.enabled };
              if (!entry.text.trim() && !entry.title) return text.focus();
              ev.target.disabled = true;
              const entries = book.entries.slice();
              if (k >= 0) entries[k] = entry;
              else entries.push(entry);
              try {
                await save(entries);
              } catch (err) {
                toast(err.message);
                ev.target.disabled = false;
              }
            },
          }, 'Save'),
        ),
      );
    });
  }

  // ------------------------------------------------------- the editors

  /** Opens the editor for a world or character; an empty [id] for a new
   *  one. A draft left before is offered first. */
  async function openEditor(kind, id) {
    let info;
    try {
      info = await call('voces.' + kind, { id });
    } catch (e) {
      return toast(e.message);
    }
    const saved = kind === 'world' ? info.world : info.character;
    const start = Object.assign(blank(kind, info), saved ? JSON.parse(JSON.stringify(saved)) : {});
    if (kind === 'character') start.visits = start.visits !== false;
    if (saved && saved.art == null) delete start.art;
    const page = { kind: 'edit', what: kind, id, info, item: start, pic: null, picRef: info.picture || null, art: null, startSig: '' };
    const go = (item, pic) => {
      page.item = item;
      if (pic) page.pic = pic;
      page.startSig = sigOf(page);
      page.onLeave = () => stashEditor(page);
      openPage(Object.assign(page, { load: async () => refreshArt(page) }));
    };
    const d = info.draft;
    if (!d) return go(start);
    sheet('Pick up your draft?', (body, close) => {
      body.append(h('p', { text: 'You left ' + (saved ? saved.name : 'a new ' + kind) + ' half done' + (d.saved ? ' (' + when(d.saved) + ')' : '') + '. Carry on with it, or start from ' + (saved ? 'what is saved' : 'scratch') + '?' }));
      body.append(
        h(
          'div.actions',
          null,
          h('button.btn', { type: 'button', onclick: () => { close(); call('voces.draft.drop', { kind, id }).catch(() => {}); go(start); } }, 'Discard draft'),
          h('button.btn.go', { type: 'button', onclick: () => { close(); go(Object.assign({}, start, d.item, { id: start.id }), d.cleared ? { clear: true } : d.picture ? { ref: d.picture } : null); } }, 'Carry on'),
        ),
      );
    });
  }

  function blank(kind, info) {
    if (kind === 'world') return { id: '', name: '', line: '', setting: '', tags: [], adult: false, cast: [], lorebooks: [], openings: [], chatExamples: [], narratorLed: false, guests: 'none', guestIds: [], barred: [], art: seed() };
    return { id: '', name: '', line: '', pronouns: '', tags: [], looksTags: [], sections: (info.parts || []).map((p) => ({ heading: p, text: '' })), art: seed(), visits: true };
  }

  const seed = () => Math.floor(Math.random() * 2147483647);

  function sigOf(page) {
    return JSON.stringify([page.item, page.pic && (page.pic.ref || page.pic.clear || page.pic.data && page.pic.data.length)]);
  }

  async function refreshArt(page) {
    try {
      page.art = await call('voces.ai', { what: 'art', name: page.item.name || '', seed: page.item.art });
    } catch (e) {
      page.art = null;
    }
  }

  function picArg(page) {
    if (!page.pic) return null;
    if (page.pic.clear) return { clear: true };
    if (page.pic.ref) return { ref: page.pic.ref };
    if (page.pic.data) return { data: page.pic.data };
    return null;
  }

  /** Left without Save or Cancel: what was typed waits as a draft. */
  function stashEditor(page) {
    if (page.saved || sigOf(page) === page.startSig) return;
    call('voces.draft.keep', { kind: page.what, id: page.id, item: page.item, picture: picArg(page) })
      .then(() => toast('Kept as a draft.'))
      .catch(() => {});
  }

  function leaveEditor(page) {
    if (sigOf(page) === page.startSig) {
      page.onLeave = null;
      return closePage(page);
    }
    sheet('Keep this as a draft?', (body, close) => {
      body.append(h('p', { text: 'What you changed isn’t saved yet.' }));
      body.append(
        h(
          'div.list',
          null,
          menuItem('Save as draft', () => { close(); closePage(page); }, false, 'Pick it up later, here or on your PC'),
          menuItem('Discard', () => { close(); page.onLeave = null; call('voces.draft.drop', { kind: page.what, id: page.id }).catch(() => {}); closePage(page); }, true),
          menuItem('Keep editing', close),
        ),
      );
    });
  }

  async function saveEditor(page, btn) {
    btn.disabled = true;
    try {
      const r = await call('voces.' + page.what + '.save', { item: page.item, picture: picArg(page) }, 60000);
      page.saved = true;
      page.onLeave = null;
      toast((page.item.name || 'It') + ' is saved.');
      closePage(page);
      const under = topPage();
      if (under && under.kind === page.what && under.id === r.id) loadPage(under);
      else if (!page.id) openPage({ kind: page.what, id: r.id });
      loadVoces();
    } catch (e) {
      toast(e.message);
      btn.disabled = false;
    }
  }

  function renderEditor(page) {
    const isWorld = page.what === 'world';
    const title = (page.id ? 'Edit ' : 'New ') + (isWorld ? 'world' : 'character');
    const save = h('button.pill.on', { type: 'button', onclick: (e) => saveEditor(page, e.currentTarget) }, 'Save');
    const header = h('header.bar', null, h('button.icon-btn.plain', { type: 'button', 'aria-label': 'Cancel', onclick: () => leaveEditor(page) }, icon('close')), h('span.titles', null, h('b', { text: title })), save);
    const body = h('div.scroll.page.editor');
    if (isWorld) worldEditor(page, body);
    else characterEditor(page, body);
    return h('section.screen.page-screen', { 'aria-label': title }, header, body);
  }

  // Fields bound to the item being edited.

  function textField(label, obj, key, opts) {
    opts = opts || {};
    const el = h(opts.rows ? 'textarea.field' : 'input.field', { type: opts.rows ? null : 'text', rows: opts.rows || null, placeholder: opts.placeholder || '', 'aria-label': label, maxlength: opts.max || null });
    el.value = (opts.list ? (obj[key] || []).join(', ') : obj[key]) || '';
    const count = opts.max ? h('span.count', { text: el.value.length + ' / ' + opts.max }) : null;
    el.addEventListener('input', () => {
      obj[key] = opts.list ? el.value.split(',').map((x) => x.trim()).filter(Boolean) : el.value;
      if (count) count.textContent = el.value.length + ' / ' + opts.max;
      if (opts.onInput) opts.onInput();
    });
    if (opts.list) el.addEventListener('blur', () => (el.value = (obj[key] || []).join(', ')));
    return h('label.efield', null, h('span.lbl', null, label, count), el, opts.hint ? h('span.hint', { text: opts.hint }) : null);
  }

  function switchRow(label, sub, obj, key, after) {
    const b = h('button.item.switch-row', { type: 'button', role: 'switch', 'aria-checked': obj[key] ? 'true' : 'false', onclick: () => { obj[key] = !obj[key]; if (after) after(); else { b.setAttribute('aria-checked', obj[key] ? 'true' : 'false'); b.querySelector('.switch').classList.toggle('on', !!obj[key]); } } }, h('span.grow', null, h('b', { text: label }), sub ? h('span', { text: sub }) : null), h('span.switch' + (obj[key] ? '.on' : '')));
    return b;
  }

  function editorCard(label, ...kids) {
    return h('section.ecard', null, h('h3', { text: label }), ...kids);
  }

  function rerender(page) {
    const sc = $('.editor');
    const top = sc ? sc.scrollTop : 0;
    render();
    const now = $('.editor');
    if (now) now.scrollTop = top;
  }

  /** "Describe it / them": the chat model fills the item in from an idea. */
  function describeSheet(page) {
    const isWorld = page.what === 'world';
    sheet(isWorld ? 'Describe it' : 'Describe them', (body, close) => {
      body.append(h('p', { text: isWorld ? 'A line or two about the world. The model writes the rest; you can change all of it.' : 'A line or two about who they are. The model writes the sheet; you can change all of it.' }));
      const idea = h('textarea.field', { rows: 4, placeholder: isWorld ? 'A rainy port town of smugglers and lamplighters' : 'A sharp-tongued smuggler captain who owes no one', 'aria-label': 'Your idea' });
      body.append(idea);
      const go = h('button.btn.go', {
        type: 'button',
        onclick: async () => {
          if (!idea.value.trim()) return idea.focus();
          go.disabled = true;
          go.textContent = 'Writing…';
          try {
            const r = await call('voces.ai', { what: isWorld ? 'describeWorld' : 'describeCharacter', idea: idea.value, adult: !!page.item.adult }, 300000);
            const it = page.item;
            if (isWorld) {
              Object.assign(it, { name: r.name || it.name, line: r.line || it.line, setting: r.setting || it.setting, tags: r.tags && r.tags.length ? r.tags : it.tags });
              if (r.opening) {
                const empty = it.openings.findIndex((o) => !o.text.trim());
                if (empty >= 0) it.openings[empty] = r.opening;
                else it.openings.push(r.opening);
              }
            } else {
              const own = (it.sections || []).filter((s) => s.text.trim() && !(page.info.parts || []).includes(s.heading.trim()));
              Object.assign(it, { name: r.name || it.name, pronouns: r.pronouns || it.pronouns, line: r.line || it.line, tags: r.tags || it.tags, looksTags: r.looksTags && r.looksTags.length ? r.looksTags : it.looksTags, sections: (r.sections || []).concat(own) });
            }
            close();
            rerender(page);
          } catch (e) {
            toast(e.message);
            go.disabled = false;
            go.textContent = 'Write it';
          }
        },
      }, 'Write it');
      body.append(h('div.actions', { style: { marginTop: '12px' } }, h('button.btn', { type: 'button', onclick: close }, 'Cancel'), go));
    });
  }

  /** The picture of a world or character: upload, draw, colours, none. */
  function pictureCard(page) {
    const isWorld = page.what === 'world';
    const shown = page.pic ? (page.pic.clear ? null : page.pic) : page.picRef ? { ref: page.picRef } : null;
    const box = h('div.pic-box' + (isWorld ? '.wide' : '.tall'));
    const art = page.art;
    artStyle(art, null, box);
    if (shown && shown.url) box.style.backgroundImage = 'url("' + shown.url + '")';
    else if (shown && shown.ref) artStyle(art, shown.ref, box);
    if (!shown) box.append(h('span.initial', { text: (page.item.name || '?').trim().charAt(0).toUpperCase() }));
    const file = h('input', { type: 'file', accept: 'image/*', style: { display: 'none' } });
    file.addEventListener('change', async () => {
      const f = file.files && file.files[0];
      if (!f) return;
      try {
        const blob = await api.shrink(f, 2048);
        const buf = new Uint8Array(await blob.arrayBuffer());
        let bin = '';
        for (let i = 0; i < buf.length; i += 0x8000) bin += String.fromCharCode.apply(null, buf.subarray(i, i + 0x8000));
        page.pic = { data: btoa(bin), url: URL.createObjectURL(blob) };
        rerender(page);
      } catch (e) {
        toast(e.message);
      }
    });
    const row = h(
      'div.chips',
      { style: { marginTop: '10px' } },
      h('button.pill', { type: 'button', onclick: () => file.click() }, 'Upload'),
      api.canDraw() ? h('button.pill', { type: 'button', onclick: () => drawSheet(page) }, icon('brush'), 'Draw it') : null,
      h('button.pill', { type: 'button', onclick: async () => { page.item.art = seed(); await refreshArt(page); rerender(page); } }, 'Shuffle colours'),
      shown ? h('button.pill', { type: 'button', onclick: () => { page.pic = { clear: true }; rerender(page); } }, 'Remove picture') : null,
    );
    return editorCard(isWorld ? 'Look' : 'Portrait', box, file, row);
  }

  function drawSheet(page) {
    const isWorld = page.what === 'world';
    sheet(isWorld ? 'Draw the world' : 'Draw a portrait', (body, close) => {
      const prompt = h('textarea.field', { rows: 4, 'aria-label': 'What to draw', placeholder: 'Writing a start from what you wrote…' });
      const shot = h('div.draw-try' + (isWorld ? '.wide' : '.tall'));
      let got = null;
      const keep = h('button.btn.go', { type: 'button', disabled: true, onclick: () => { page.pic = { ref: got }; close(); rerender(page); } }, 'Keep it');
      const draw = h('button.btn', {
        type: 'button',
        onclick: async () => {
          if (!prompt.value.trim()) return prompt.focus();
          draw.disabled = true;
          draw.textContent = 'Drawing…';
          shot.textContent = '';
          shot.append(h('div.spinner', { style: { margin: 'auto' } }));
          try {
            const r = await call('voces.draw', { prompt: prompt.value, shape: isWorld ? 'landscape' : 'portrait' }, 900000);
            got = r.ref;
            shot.textContent = '';
            const p = await picture(r.ref, true);
            shot.append(h('img', { src: p.url, alt: '' }));
            keep.disabled = false;
          } catch (e) {
            shot.textContent = '';
            shot.append(h('span.note', { text: e.message }));
          }
          draw.disabled = false;
          draw.textContent = got ? 'Draw again' : 'Draw';
        },
      }, 'Draw');
      body.append(h('p', { text: 'Picture tags work best. Each try takes a little while on your PC.' }), prompt, shot, h('div.actions', { style: { marginTop: '12px' } }, h('button.btn', { type: 'button', onclick: close }, 'Close'), draw, keep));
      call('voces.ai', { what: 'prompt', kind: page.what, item: page.item })
        .then((r) => { if (!prompt.value) prompt.value = r.prompt; })
        .catch(() => {});
    });
  }

  function worldEditor(page, body) {
    const w = page.item;
    const i = page.info;
    body.append(
      editorCard(
        'Basics',
        h('div.chips', { style: { marginBottom: '10px' } }, h('button.pill', { type: 'button', onclick: () => describeSheet(page) }, icon('sparkle'), 'Describe it')),
        textField('Name', w, 'name', { placeholder: 'e.g. Ember Coast' }),
        textField('One line', w, 'line', { placeholder: 'Smugglers, lamplighters and a Crown that wants them hanged' }),
        textField('Setting and tone', w, 'setting', { rows: 8, placeholder: 'What the narrator should know: the place, its people, its rules, its mood.' }),
        i.mature || w.adult ? switchRow('For adults (18+)', 'Explicit scenes allowed; mature tags', w, 'adult', () => { if (!w.adult) w.tags = w.tags.filter((t) => !i.tags.mature.includes(t)); rerender(page); }) : null,
        switchRow('The narrator runs everything', 'No set cast: the narrator plays everyone', w, 'narratorLed'),
      ),
    );
    body.append(pictureCard(page));
    // Tags: up to three, the first is the main one.
    const pool = i.tags.all.concat(w.adult ? i.tags.mature : []);
    const picked = h('div.chips', null, w.tags.map((t, k) => h('span.pill.on.tag-picked', null, k === 0 ? '★ ' + t : t, k > 0 ? h('button.mini', { type: 'button', 'aria-label': 'Make ' + t + ' the main tag', onclick: () => { w.tags.splice(k, 1); w.tags.unshift(t); rerender(page); } }, '★') : null, h('button.mini', { type: 'button', 'aria-label': 'Remove ' + t, onclick: () => { w.tags.splice(k, 1); rerender(page); } }, '×'))));
    const all = h('div.chips', { style: { marginTop: '10px' } }, pool.filter((t) => !w.tags.includes(t)).map((t) => h('button.pill', { type: 'button', title: i.tags.means[t] || '', disabled: w.tags.length >= i.tags.max, onclick: () => { w.tags.push(t); rerender(page); } }, t)));
    const suggest = h('button.pill', { type: 'button', onclick: async () => { suggest.disabled = true; suggest.textContent = 'Suggesting…'; try { const r = await call('voces.ai', { what: 'tags', name: w.name, line: w.line, setting: w.setting, adult: !!w.adult }, 300000); w.tags = r.tags; rerender(page); } catch (e) { toast(e.message); suggest.disabled = false; suggest.textContent = 'Suggest'; } } }, icon('sparkle'), 'Suggest');
    const means = w.tags.length ? h('div.hint-list', null, w.tags.map((t) => h('p.note', null, h('b', { text: t + ': ' }), i.tags.means[t] || ''))) : null;
    body.append(editorCard('Tags', h('p.note', { text: 'Up to ' + i.tags.max + '. The first (★) is the main one: the story revolves around it.' }), picked, means, all, h('div.chips', { style: { marginTop: '10px' } }, suggest)));
    // Cast and lore.
    const toggle = (list, id) => { const k = list.indexOf(id); if (k >= 0) list.splice(k, 1); else list.push(id); rerender(page); };
    const castChips = h('div.chips', null, i.characters.map((c) => h('button.pill' + (w.cast.includes(c.id) ? '.on' : ''), { type: 'button', 'aria-pressed': w.cast.includes(c.id) ? 'true' : 'false', onclick: () => toggle(w.cast, c.id) }, personAv(c, 20), c.name)));
    const bookChips = h('div.chips', null, i.lorebooks.map((b) => h('button.pill' + (w.lorebooks.includes(b.id) ? '.on' : ''), { type: 'button', 'aria-pressed': w.lorebooks.includes(b.id) ? 'true' : 'false', onclick: () => toggle(w.lorebooks, b.id) }, b.name)));
    const guests = h('div.seg', null, [['none', 'Off'], ['anyone', 'Anyone who fits'], ['picked', 'Only these']].map(([id, label]) => h('button', { type: 'button', 'aria-pressed': (w.guests || 'none') === id ? 'true' : 'false', onclick: () => { w.guests = id; rerender(page); } }, label)));
    const outside = i.characters.filter((c) => !w.cast.includes(c.id) && c.visits !== false);
    let guestList = null;
    if (w.guests === 'anyone' && outside.length) {
      w.barred = w.barred || [];
      guestList = h('div', null, h('p.note', { text: 'Never here:', style: { margin: '10px 0 6px' } }), h('div.chips', null, outside.map((c) => h('button.pill' + (w.barred.includes(c.id) ? '.on' : ''), { type: 'button', onclick: () => toggle(w.barred, c.id) }, personAv(c, 20), c.name))));
    } else if (w.guests === 'picked') {
      w.guestIds = w.guestIds || [];
      guestList = h('div', null, h('p.note', { text: 'Who may turn up:', style: { margin: '10px 0 6px' } }), h('div.chips', null, outside.map((c) => h('button.pill' + (w.guestIds.includes(c.id) ? '.on' : ''), { type: 'button', onclick: () => toggle(w.guestIds, c.id) }, personAv(c, 20), c.name))));
    }
    body.append(
      editorCard(
        'Cast and lore',
        h('p.note', { text: 'Who lives here', style: { margin: '0 0 6px' } }),
        i.characters.length ? castChips : h('p.note', { text: 'No characters yet. Make some under Characters.' }),
        h('p.note', { text: 'Lorebooks', style: { margin: '14px 0 6px' } }),
        i.lorebooks.length ? bookChips : h('p.note', { text: 'No lorebooks yet.' }),
        h('p.note', { text: 'Guests from other worlds', style: { margin: '14px 0 6px' } }),
        guests,
        guestList,
      ),
    );
    // Openings.
    const openings = h('div.list');
    w.openings.forEach((o, k) => {
      const write = h('button.pill', { type: 'button', onclick: () => writeOpening(page, k, write) }, icon('sparkle'), 'Write it for me');
      openings.append(
        h(
          'div.opening',
          null,
          textField('Title', o, 'title', { placeholder: 'The back room' }),
          textField('How it begins', o, 'text', { rows: 5, placeholder: 'Rain hammers the shutters…' }),
          h('div.chips', null, write, h('button.pill', { type: 'button', onclick: () => { w.openings.splice(k, 1); rerender(page); } }, 'Remove')),
        ),
      );
    });
    const more = h('button.pill', { type: 'button', onclick: () => writeOpening(page, -1, more) }, icon('sparkle'), 'Write one for me');
    body.append(editorCard('Openings', openings, h('div.chips', { style: { marginTop: '10px' } }, h('button.pill', { type: 'button', onclick: () => { w.openings.push({ title: '', text: '' }); rerender(page); } }, icon('plus', 14), 'Add an opening'), more)));
    // Chat examples.
    w.chatExamples = w.chatExamples || [];
    const ex = h('div.list');
    w.chatExamples.forEach((x, k) => {
      const holder = { v: x };
      ex.append(h('div', null, textField('Example ' + (k + 1), holder, 'v', { rows: 5, max: i.maxExampleChars, onInput: () => (w.chatExamples[k] = holder.v) }), h('button.pill', { type: 'button', onclick: () => { w.chatExamples.splice(k, 1); rerender(page); } }, 'Remove')));
    });
    body.append(editorCard('Chat examples', h('p.note', { text: 'How replies here should read. The narrator takes them as style only.' }), ex, w.chatExamples.length < i.maxExamples ? h('div.chips', { style: { marginTop: '10px' } }, h('button.pill', { type: 'button', onclick: () => { w.chatExamples.push(''); rerender(page); } }, icon('plus', 14), 'Add an example')) : null));
  }

  async function writeOpening(page, k, btn) {
    const w = page.item;
    btn.disabled = true;
    const was = btn.textContent;
    btn.textContent = 'Writing…';
    try {
      const others = w.openings.filter((o, n) => n !== k && o.text.trim());
      const o = await call('voces.ai', { what: 'opening', world: Object.assign({}, w, { openings: others }), idea: k >= 0 ? w.openings[k].title : '' }, 300000);
      if (k >= 0) {
        if (!w.openings[k].title.trim()) w.openings[k].title = o.title;
        w.openings[k].text = o.text;
      } else w.openings.push(o);
      rerender(page);
    } catch (e) {
      toast(e.message);
      btn.disabled = false;
      btn.textContent = was;
    }
  }

  function characterEditor(page, body) {
    const c = page.item;
    body.append(
      editorCard(
        'Basics',
        h('div.chips', { style: { marginBottom: '10px' } }, h('button.pill', { type: 'button', onclick: () => describeSheet(page) }, icon('sparkle'), 'Describe them')),
        textField('Name', c, 'name'),
        textField('Pronouns', c, 'pronouns', { placeholder: 'she/her' }),
        textField('One line', c, 'line', { placeholder: 'Smuggler captain, owes no one' }),
        textField('Traits', c, 'tags', { list: true, placeholder: 'bold, witty, secretive' }),
        switchRow('Can turn up in other worlds', 'As a guest, where a world lets guests in', c, 'visits'),
      ),
    );
    const looks = h('button.pill', {
      type: 'button',
      onclick: async () => {
        const text = (c.sections || []).filter((s) => /look|appear|body|physic|outfit/i.test(s.heading)).map((s) => s.text).join('\n');
        looks.disabled = true;
        try {
          const r = await call('voces.ai', { what: 'looks', looks: text, pronouns: c.pronouns || '' }, 300000);
          c.looksTags = r.looksTags;
          rerender(page);
        } catch (e) {
          toast(e.message);
          looks.disabled = false;
        }
      },
    }, icon('sparkle'), 'From Looks');
    const card = pictureCard(page);
    card.append(textField('Picture tags', c, 'looksTags', { list: true, placeholder: 'long black hair, green eyes', hint: 'How they look, as tags: what Draw it starts from.' }), h('div.chips', null, looks));
    body.append(card);
    const parts = h('div.list');
    (c.sections || []).forEach((sec, k) => {
      parts.append(
        h(
          'div.opening',
          null,
          textField('Heading', sec, 'heading'),
          textField(sec.heading || 'Text', sec, 'text', { rows: 5 }),
          h('div.chips', null, h('button.pill', { type: 'button', onclick: () => { c.sections.splice(k, 1); rerender(page); } }, 'Remove this part')),
        ),
      );
    });
    body.append(editorCard('Sheet', h('p.note', { text: 'Each part has a heading of your own; rename, remove or add parts.' }), parts, h('div.chips', { style: { marginTop: '10px' } }, h('button.pill', { type: 'button', onclick: () => { c.sections = c.sections || []; c.sections.push({ heading: '', text: '' }); rerender(page); } }, icon('plus', 14), 'Add a part'))));
  }

  // ======================================================= imports
  //
  // What the PC's Import brings in: a card or lorebook file, a Soulkyn
  // link, a backstory as text and a Soulkyn chat (.csv). The PC reads a
  // file or link first and shows what it holds; nothing is saved before
  // Import is pressed.

  function importSheet() {
    sheet('Import', (body, close) => {
      const cardFile = h('input', { type: 'file', accept: '.json,.png,application/json,image/png', style: { display: 'none' } });
      const chatFile = h('input', { type: 'file', accept: '.csv,text/csv', style: { display: 'none' } });
      const picked = (input) => async () => {
        const f = input.files && input.files[0];
        if (!f) return;
        close();
        await importFile(f);
      };
      cardFile.addEventListener('change', picked(cardFile));
      chatFile.addEventListener('change', picked(chatFile));
      body.append(
        cardFile,
        chatFile,
        h(
          'div.list',
          null,
          menuItem('A card or lorebook file', () => cardFile.click(), false, 'Character cards (JSON or PNG), lorebooks'),
          menuItem('A Soulkyn link', () => { close(); importLink(); }, false, 'Characters, and RPG or World cards as worlds'),
          menuItem('A backstory from text', () => { close(); openPage({ kind: 'backstory', load: async () => {} }); }, false, 'Pasted or from a .txt file, as a new world or added to one'),
          menuItem('A Soulkyn chat (.csv)', () => chatFile.click(), false, 'A chat you exported there, as a story to go on'),
        ),
      );
    });
  }

  /** A picked file as base64, for the PC. */
  function fileData(f) {
    return new Promise((yes, no) => {
      const r = new FileReader();
      r.onload = () => yes(String(r.result).replace(/^data:[^,]*,/, ''));
      r.onerror = () => no(new Error('That file couldn’t be read.'));
      r.readAsDataURL(f);
    });
  }

  async function importFile(f) {
    if (f.size > 30 * 1024 * 1024) return toast('That file is too big to import (30 MB at most).');
    toast('Reading ' + f.name + '…');
    try {
      const r = await call('voces.import.file', { name: f.name, data: await fileData(f) }, 180000);
      if (r.chat) chatSheet(r);
      else cardSheet(r);
    } catch (e) {
      toast(e.message);
    }
  }

  function importLink() {
    askText('A Soulkyn link', { label: 'Link', placeholder: 'https://soulkyn.com/@name', go: 'Read it', text: 'VoxCordis reads the public page. Your own characters’ full sheets need your PC, where you can sign in.' }, async (url) => {
      const r = await call('voces.import.link', { url }, 90000);
      cardSheet(r);
    });
  }

  /** What a card or lorebook holds, and how to bring it in. */
  function cardSheet(r) {
    const card = r.card;
    const book = r.lorebook;
    const choice = { world: !!(card && card.game), picture: false };
    sheet(card ? 'Bring in ' + card.name + ' as…' : 'Import ' + book.name, (body, close) => {
      if (card) {
        if (card.line) body.append(h('p.note', { text: card.line, style: { margin: '0 0 8px' } }));
        if (card.game) body.append(h('p', { text: 'This card was made for roleplay, so a world fits it best.' }));
        const opt = (world, label, sub) => {
          const b = h('button.item' + (choice.world === world ? '.on' : ''), { type: 'button', role: 'radio', 'aria-checked': choice.world === world ? 'true' : 'false', onclick: () => { choice.world = world; for (const x of b.parentNode.children) { const on = x === b; x.classList.toggle('on', on); x.setAttribute('aria-checked', on ? 'true' : 'false'); } } }, h('span.grow', null, h('b', { text: label }), h('span.wrap', { text: sub })));
          return b;
        };
        body.append(
          h(
            'div.list',
            { role: 'radiogroup' },
            opt(false, 'A character', 'One person, for any world’s cast or for you to play.'),
            opt(true, 'A world the narrator runs', 'Its story becomes the setting and a lorebook, people it names become characters, and the narrator voices the rest.'),
          ),
        );
        if (card.pictureFrom) body.append(h('div.list', { style: { marginTop: '6px' } }, switchRow('Download its picture', 'From ' + card.pictureFrom, choice, 'picture')));
      }
      if (book) body.append(h('p', { text: (card ? 'With its lorebook: ' : 'A lorebook with ') + book.entries + (book.entries === 1 ? ' entry.' : ' entries.') }));
      if ((r.notes || []).length) body.append(h('ul.notes', null, r.notes.map((n) => h('li.note', { text: n }))));
      const go = h('button.btn.go', { type: 'button' }, 'Import');
      const names = {};
      const save = async () => {
        go.disabled = true;
        try {
          const got = await call('voces.import.save', { token: r.token, world: choice.world, picture: choice.picture, names }, 120000);
          if (got.clash) {
            const k = got.clash;
            go.disabled = false;
            return askText(k.name + ' is already here', { text: 'Nothing is replaced: the new ' + k.kind + ' needs a name of its own.', value: k.suggest, label: 'Name', go: 'Use this name' }, async (name) => {
              names[k.kind] = name;
              await save();
            });
          }
          close();
          toast((got.name || 'It') + ' is in your library.' + (got.cast ? ' ' + got.cast + (got.cast === 1 ? ' person' : ' people') + ' came with it.' : ''));
          loadVoces();
          if (got.world) openPage({ kind: 'world', id: got.world });
          else if (got.character) openPage({ kind: 'character', id: got.character });
          else if (got.lorebook) openPage({ kind: 'lorebook', id: got.lorebook });
        } catch (e) {
          toast(e.message);
          go.disabled = false;
        }
      };
      go.addEventListener('click', save);
      body.append(h('div.actions', { style: { marginTop: '14px' } }, h('button.btn', { type: 'button', onclick: () => { call('voces.import.drop', { token: r.token }).catch(() => {}); close(); } }, 'Cancel'), go));
    });
  }

  /** A Soulkyn chat export: where it goes and who you play. */
  function chatSheet(r) {
    const c = r.chat;
    const day = (ms) => new Date(ms).toLocaleDateString(undefined, { month: 'short', day: 'numeric', year: 'numeric' });
    const pick = { how: c.game ? 'narrator' : 'character', world: c.world || '', player: c.player || '', adult: !!c.mature, title: c.kyn };
    sheet('A story from a Soulkyn chat', (body, close) => {
      body.append(h('p', { text: c.messages + ' messages with ' + c.kyn + ', ' + day(c.first) + ' to ' + day(c.last) + '. They become the story so far, and you go on from the last one.' }));
      body.append(h('p.note', { text: 'Once it opens, Voces Mundi reads it through for its people and notes, a part at a time, with the chat model.', style: { margin: '0 0 10px' } }));
      const holder = { title: pick.title };
      body.append(textField('Title', holder, 'title'));
      const where = h('div');
      const drawWhere = () => {
        where.textContent = '';
        const seg = h('div.seg', { style: { margin: '12px 0 8px' } }, [['narrator', 'Narrator world'], ['character', 'With ' + c.kyn], ['existing', 'A world you have']].map(([id, label]) => h('button', { type: 'button', disabled: id === 'existing' && !c.worlds.length, 'aria-pressed': pick.how === id ? 'true' : 'false', onclick: () => { pick.how = id; drawWhere(); } }, label)));
        const blurb = { narrator: c.kyn + ' played everyone: the narrator goes on doing that.', character: c.kyn + ' is one person, who goes on speaking for themselves.', existing: 'Its setting, cast and lore carry the story on.' }[pick.how];
        where.append(seg, h('p.note', { text: blurb, style: { margin: '0 0 8px' } }));
        if (pick.how === 'existing') {
          const sel = h('select.field', { 'aria-label': 'World' }, c.worlds.map((w) => h('option', { value: w.id, text: w.name })));
          sel.value = pick.world || (c.worlds[0] && c.worlds[0].id) || '';
          pick.world = sel.value;
          sel.addEventListener('change', () => (pick.world = sel.value));
          where.append(sel);
        } else if (c.mature) {
          where.append(h('div.list', null, switchRow('18+ world', 'For mature stories', pick, 'adult')));
        }
      };
      drawWhere();
      body.append(where);
      const who = h('select.field', { 'aria-label': 'Who you play' }, h('option', { value: '', text: 'New: ' + c.persona }), c.players.map((p) => h('option', { value: p.id, text: p.line ? p.name + ' · ' + p.line : p.name })));
      who.value = pick.player;
      who.addEventListener('change', () => (pick.player = who.value));
      body.append(h('label.efield', { style: { marginTop: '12px' } }, h('span.lbl', null, 'Who you play'), who, h('span.hint', { text: 'You went by ' + c.persona + ' in the chat.' })));
      const go = h('button.btn.go', {
        type: 'button',
        onclick: async () => {
          if (!holder.title.trim()) return toast('Give the story a title.');
          go.disabled = true;
          try {
            const got = await call('voces.chat.save', { token: r.token, how: pick.how, world: pick.world, player: pick.player, adult: pick.how !== 'existing' && pick.adult, title: holder.title }, 180000);
            close();
            loadVoces();
            openStory(got.story);
          } catch (e) {
            toast(e.message);
            go.disabled = false;
          }
        },
      }, 'Import');
      body.append(h('div.actions', { style: { marginTop: '14px' } }, h('button.btn', { type: 'button', onclick: () => { call('voces.import.drop', { token: r.token }).catch(() => {}); close(); } }, 'Cancel'), go));
    });
  }

  // A backstory from text: a page of its own, with what it would add.

  function backstoryPage(page, body, header) {
    const b = page.bs || (page.bs = { text: '', into: '', name: '', adult: false, startInSetting: false, flipped: [], unticked: [], plan: null });
    const worlds = (S.voces && S.voces.worlds) || [];
    const mature = !!(S.voces && S.voces.mature);
    const go = h('button.pill.on', { type: 'button', onclick: () => saveBackstory(page, go) }, 'Import');
    header.append(go);
    const preview = h('div.bs-preview');
    let timer = null;
    const later = () => {
      clearTimeout(timer);
      timer = setTimeout(() => planBackstory(page, preview), 500);
    };
    const text = h('textarea.field', { rows: 9, placeholder: 'Paste it here…', 'aria-label': 'The backstory' });
    text.value = b.text;
    text.addEventListener('input', () => {
      b.text = text.value;
      later();
    });
    const file = h('input', { type: 'file', accept: '.txt,.md,text/plain,text/markdown', style: { display: 'none' } });
    file.addEventListener('change', async () => {
      const f = file.files && file.files[0];
      if (!f) return;
      try {
        b.text = await f.text();
        text.value = b.text;
        planBackstory(page, preview);
      } catch (e) {
        toast('That file couldn’t be read as text.');
      }
    });
    const where = h('select.field', { 'aria-label': 'Where it goes' }, h('option', { value: '', text: 'A new world' }), worlds.map((w) => h('option', { value: w.id, text: 'Added to ' + w.name })));
    where.value = b.into;
    const extra = h('div', { style: { display: 'flex', flexDirection: 'column', gap: '10px' } });
    const drawExtra = () => {
      extra.textContent = '';
      if (!b.into) {
        extra.append(textField('World name', b, 'name', { placeholder: 'e.g. Ember Coast' }));
        if (mature) extra.append(switchRow('18+ world', 'For mature stories', b, 'adult'));
      } else if (b.plan && b.plan.hasSetting) {
        extra.append(switchRow('Also add the start to Setting and tone', 'Off keeps the setting as it is and puts the start in the lorebook instead.', b, 'startInSetting', () => { drawExtra(); planBackstory(page, preview); }));
      }
    };
    where.addEventListener('change', () => {
      b.into = where.value;
      b.unticked = [];
      b.flipped = [];
      planBackstory(page, preview).then(drawExtra);
      drawExtra();
    });
    drawExtra();
    page.drawExtra = drawExtra;
    body.append(
      editorCard('The backstory', text, file, h('div.chips', null, h('button.pill', { type: 'button', onclick: () => file.click() }, 'Open a .txt or .md file'))),
      editorCard('Where it goes', where, extra),
      editorCard('What it will add', preview),
      h('p.note', { text: 'How it is split: the start (about 1800 characters) becomes Setting and tone; the rest is cut at headings or paragraphs into lorebook entries; people listed by name, like “Mira: captain of…”, become characters. You can change all of it afterwards.', style: { margin: '4px 16px 24px' } }),
    );
    if (b.plan) drawPlan(page, preview);
    else preview.append(h('p.note', { text: 'Nothing yet. Paste the text above.' }));
  }

  async function planBackstory(page, preview) {
    const b = page.bs;
    if (!b.text.trim()) {
      b.plan = null;
      preview.textContent = '';
      preview.append(h('p.note', { text: 'Nothing yet. Paste the text above.' }));
      return;
    }
    const ask = ++page.asked;
    try {
      const plan = await call('voces.backstory.plan', { text: b.text, into: b.into, startInSetting: b.startInSetting, flipped: b.flipped }, 60000);
      if (ask !== page.asked) return;
      const hadSetting = b.plan && b.plan.hasSetting;
      b.plan = plan;
      drawPlan(page, preview);
      if (!!hadSetting !== !!plan.hasSetting && page.drawExtra) page.drawExtra();
    } catch (e) {
      if (ask === page.asked) toast(e.message);
    }
  }

  function drawPlan(page, preview) {
    const b = page.bs;
    const p = b.plan;
    preview.textContent = '';
    if (p.cut) preview.append(h('p.note', { text: 'The text is long; only the first ' + p.max + ' characters are used.' }));
    if (p.empty) return preview.append(h('p.note', { text: 'This text adds nothing yet.' }));
    preview.append(
      h('p', {
        text: p.settingAdded === 0 ? 'Setting and tone: unchanged.' : p.settingAfter === p.settingAdded ? 'Setting and tone: ' + p.settingAdded + ' characters (always known to the narrator).' : 'Setting and tone: +' + p.settingAdded + ' characters after what is there (' + p.settingAfter + ' in all).',
      }),
    );
    if (p.settingAfter > 2400) preview.append(h('p.note', { text: 'That is a long setting, and the narrator reads all of it every turn. Moving some to the lorebook keeps stories quicker.' }));
    if (p.entries.length) {
      preview.append(h('p', { text: 'Lorebook: ' + p.entries.length + (p.entries.length === 1 ? ' entry' : ' entries') + '. Switch on “always” for what the narrator must follow every turn (rules, tone, commands); the others come in only when their keywords show up in the story.' }));
      preview.append(
        h(
          'div.list',
          null,
          p.entries.map((e) => {
            const hold = { on: e.always };
            return switchRow(e.title, (e.always ? 'Always: read every turn' : e.keys.length ? 'When the story says ' + e.keys.join(', ') : 'When the story touches it') + ' · ' + e.chars + ' characters', hold, 'on', () => {
              const k = b.flipped.indexOf(e.title);
              if (k >= 0) b.flipped.splice(k, 1);
              else b.flipped.push(e.title);
              planBackstory(page, preview);
            });
          }),
        ),
      );
    } else {
      preview.append(h('p.note', { text: 'Lorebook: nothing, the text is short enough to stay in the setting.' }));
    }
    preview.append(h('p.note', { text: 'Read every turn: ' + p.alwaysChars + ' characters (about ' + Math.round(p.alwaysChars / 3.8) + ' tokens).' }));
    if (p.people.length) {
      preview.append(h('p', { text: 'Characters it names (switch off the ones to leave out):', style: { marginTop: '10px' } }));
      preview.append(
        h(
          'div.list',
          null,
          p.people.map((person) => {
            const hold = { on: !b.unticked.includes(person.name) };
            return switchRow(person.name, person.text, hold, 'on', () => {
              const k = b.unticked.indexOf(person.name);
              if (k >= 0) b.unticked.splice(k, 1);
              else b.unticked.push(person.name);
              drawPlan(page, preview);
            });
          }),
        ),
      );
    }
    if (p.skipped.length) preview.append(h('p.note', { text: 'Left out, since they already exist as characters: ' + p.skipped.join(', ') + '.' }));
  }

  async function saveBackstory(page, btn) {
    const b = page.bs;
    if (!b.plan || b.plan.empty) return toast('Paste the backstory first.');
    if (!b.into && !b.name.trim()) return toast('Give the new world a name.');
    btn.disabled = true;
    try {
      const people = b.plan.people.map((x) => x.name).filter((n) => !b.unticked.includes(n));
      const got = await call('voces.backstory.save', { text: b.text, into: b.into, name: b.name, adult: b.adult, startInSetting: b.startInSetting, flipped: b.flipped, people }, 60000);
      page.onLeave = null;
      closePage(page);
      toast(got.name + ' is ready.' + (got.cast ? ' ' + got.cast + (got.cast === 1 ? ' person' : ' people') + ' came with it.' : ''));
      loadVoces();
      openPage({ kind: 'world', id: got.world });
    } catch (e) {
      toast(e.message);
      btn.disabled = false;
    }
  }

  return { loadVoces, renderVoces, renderStory, storyEvent, reopen, dropStory, closeStory, full: () => !!S.story || pages.length > 0 };
};
