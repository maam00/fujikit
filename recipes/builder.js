'use strict';

(() => {
  const exchange = RecipeExchangeV1;
  const byID = id => document.getElementById(id);
  const form = byID('builder');
  const preset = byID('preset');
  const pasted = byID('pasted');
  const preview = byID('preview');
  const status = byID('status');
  const feedback = byID('feedback');
  const controls = {};
  const groups = [
    ['The look', [['name', 'Recipe name'], ['film_sim', 'Film simulation'], ['dynamic_range', 'Dynamic range']]],
    ['White balance', [['white_balance', 'Mode'], ['kelvin', 'Kelvin · 2500–10000'], ['wb_shift_r', 'Shift red'], ['wb_shift_b', 'Shift blue']]],
    ['Light and color', [['highlight', 'Highlight'], ['shadow', 'Shadow'], ['color', 'Color'], ['grain', 'Grain'],
      ['color_chrome', 'Color Chrome'], ['color_chrome_fx_blue', 'Color Chrome FX Blue']]],
    ['Detail', [['sharpness', 'Sharpness'], ['noise_reduction', 'Noise reduction'], ['clarity', 'Clarity'], ['why', 'Notes (optional)']]]
  ];
  function field(key, title) {
    const spec = exchange.rule(key);
    const wrap = document.createElement('div');
    const label = document.createElement('label');
    label.htmlFor = key;
    label.textContent = title;
    let control;
    if (key === 'name' || key === 'why') {
      control = document.createElement(key === 'name' ? 'input' : 'textarea');
      control.maxLength = key === 'name' ? 100 : 500;
      control.required = key === 'name';
      wrap.className = 'wide';
    } else if (key === 'kelvin') {
      control = document.createElement('input');
      Object.assign(control, { type: 'number', min: '2500', max: '10000', step: '10', required: true });
    } else {
      control = document.createElement('select');
      if (spec.enum) spec.enum.forEach(item => control.add(new Option(item, item)));
      else {
        for (let n = spec.minimum; n <= spec.maximum; n += (spec.multipleOf ?? 1)) {
          control.add(new Option(n > 0 ? '+' + n : String(n), String(n)));
        }
      }
    }
    control.name = control.id = key;
    wrap.append(label, control);
    controls[key] = control;
    return wrap;
  }

  groups.forEach(([title, items], i) => {
    const fieldset = document.createElement('fieldset');
    const legend = document.createElement('legend');
    const number = document.createElement('span');
    number.className = 'number';
    number.textContent = '0' + (i + 1);
    legend.append(number, title);
    const grid = document.createElement('div');
    grid.className = 'grid';
    for (const [key, title] of items) grid.append(field(key, title));
    fieldset.append(legend, grid);
    byID('fields').append(fieldset);
  });
  exchange.presets.forEach((look, index) => preset.add(new Option(look.name, String(index))));

  function update() {
    feedback.textContent = '';
    controls.kelvin.disabled = controls.white_balance.value !== 'Kelvin';
    const checking = form.hidden;
    try {
      const text = checking ? pasted.value : exchange.build(Object.fromEntries(new FormData(form)));
      const { count } = exchange.validate(text);
      status.textContent = 'Valid v1 JSON · ' + count + (count === 1 ? ' look' : ' looks');
      status.classList.remove('error');
      preview.textContent = checking ? '' : text;
      preview.hidden = checking;
      byID('download').disabled = byID('copy').disabled = false;
      return text;
    } catch (e) {
      status.textContent = e.message;
      status.classList.add('error');
      preview.textContent = '';
      preview.hidden = true;
      byID('download').disabled = byID('copy').disabled = true;
      return null;
    }
  }

  function reset() {
    const look = exchange.presets[preset.selectedIndex];
    for (const [key, control] of Object.entries(controls)) {
      control.value = key === 'kelvin' ? String(look.kelvin || 5500) : String(look[key]);
    }
    update();
  }
  function mode(checking) {
    form.hidden = checking;
    byID('checker').hidden = !checking;
    byID('create').setAttribute('aria-pressed', String(!checking));
    byID('check').setAttribute('aria-pressed', String(checking));
    byID('result-heading').textContent = checking ? 'Format check' : 'Your recipe';
    update();
  }

  byID('create').addEventListener('click', () => mode(false));
  byID('check').addEventListener('click', () => mode(true));
  byID('example').addEventListener('click', () => {
    pasted.value = JSON.stringify(exchange.presets, null, 2);
    update();
    pasted.focus();
  });
  form.addEventListener('submit', event => event.preventDefault());
  form.addEventListener('input', update);
  pasted.addEventListener('input', update);
  preset.addEventListener('change', reset);
  byID('reset').addEventListener('click', reset);
  byID('copy').addEventListener('click', async () => {
    const text = update();
    if (!text) return;
    try {
      await navigator.clipboard.writeText(text);
      feedback.textContent = 'Copied to the clipboard.';
    } catch {
      if (form.hidden) {
        pasted.select();
      } else {
        const selection = window.getSelection();
        const range = document.createRange();
        range.selectNodeContents(preview);
        selection.removeAllRanges();
        selection.addRange(range);
      }
      feedback.textContent = 'Text selected. Use your device’s Copy command.';
    }
  });
  byID('download').addEventListener('click', () => {
    const text = update();
    if (!text) return;
    const url = URL.createObjectURL(exchange.download(text));
    const link = document.createElement('a');
    link.href = url;
    link.download = 'fujikit-recipe.json';
    document.body.append(link);
    link.click();
    link.remove();
    setTimeout(() => URL.revokeObjectURL(url), 30000);
    feedback.textContent = 'Download requested · fujikit-recipe.json';
  });
  reset();
  byID('tool').hidden = false;
})();
