'use strict';

// Bundled so opening the page locally never needs a server. Tests check these against
// conformance/recipe-v1/schema.json and examples/recipes/classic-chrome-day.json.
const RecipeExchangeV1 = (() => {
  const presets = [
    {"name": "Street Chrome", "film_sim": "Classic Chrome", "grain": "Weak Small", "color_chrome": "Weak", "color_chrome_fx_blue": "Off", "white_balance": "Daylight", "kelvin": 0, "wb_shift_r": 2, "wb_shift_b": -3, "dynamic_range": "DR200", "highlight": -0.5, "shadow": 1.0, "color": 1, "sharpness": -1, "noise_reduction": -4, "clarity": 0, "why": "Balanced daylight street look with restrained saturation and warm highlights"},
    {"name": "Soft Shade", "film_sim": "Pro Neg Std", "grain": "Off", "color_chrome": "Off", "color_chrome_fx_blue": "Off", "white_balance": "Auto", "kelvin": 0, "wb_shift_r": 1, "wb_shift_b": -1, "dynamic_range": "DR200", "highlight": -1.0, "shadow": 0.0, "color": 0, "sharpness": -1, "noise_reduction": -4, "clarity": 0, "why": "Gentle tonal roll-off for open-shade portraits"},
    {"name": "Noon Acros", "film_sim": "Acros+R", "grain": "Weak Small", "color_chrome": "Off", "color_chrome_fx_blue": "Off", "white_balance": "Auto", "kelvin": 0, "wb_shift_r": 0, "wb_shift_b": 0, "dynamic_range": "DR200", "highlight": 1.0, "shadow": 1.5, "color": 0, "sharpness": 1, "noise_reduction": -4, "clarity": 0, "why": "Crisp high-contrast monochrome for harsh midday light"}
  ];
  const rules = {
    shift: {
      "type": "integer",
      "minimum": -9,
      "maximum": 9
    },
    tone: {
      "type": "number",
      "minimum": -2,
      "maximum": 4,
      "multipleOf": 0.5
    },
    adjustment: {
      "type": "integer",
      "minimum": -4,
      "maximum": 4
    },
    effect: {
      "enum": [
        "Off",
        "Weak",
        "Strong"
      ]
    },
    temperature: {
      "type": "integer",
      "minimum": 2500,
      "maximum": 10000,
      "multipleOf": 10
    },
    fields: {
      "type": "object",
      "required": [
        "name",
        "film_sim",
        "grain",
        "color_chrome",
        "color_chrome_fx_blue",
        "white_balance",
        "kelvin",
        "wb_shift_r",
        "wb_shift_b",
        "dynamic_range",
        "highlight",
        "shadow",
        "color",
        "sharpness",
        "noise_reduction",
        "clarity"
      ],
      "properties": {
        "name": {
          "type": "string"
        },
        "film_sim": {
          "enum": [
            "Provia",
            "Velvia",
            "Astia",
            "Classic Chrome",
            "Reala Ace",
            "Pro Neg Hi",
            "Pro Neg Std",
            "Classic Neg",
            "Nostalgic Neg",
            "Eterna",
            "Eterna Bleach Bypass",
            "Acros",
            "Acros+Ye",
            "Acros+R",
            "Acros+G",
            "Monochrome",
            "Monochrome+Ye",
            "Monochrome+R",
            "Monochrome+G",
            "Sepia"
          ]
        },
        "grain": {
          "enum": [
            "Off",
            "Weak Small",
            "Strong Small",
            "Weak Large",
            "Strong Large"
          ]
        },
        "color_chrome": {
          "$ref": "#/$defs/effect"
        },
        "color_chrome_fx_blue": {
          "$ref": "#/$defs/effect"
        },
        "white_balance": {
          "enum": [
            "Auto",
            "Auto Ambience",
            "Daylight",
            "Shade",
            "Fluorescent 1",
            "Fluorescent 2",
            "Fluorescent 3",
            "Incandescent",
            "Kelvin"
          ]
        },
        "kelvin": {
          "anyOf": [
            {
              "const": 0
            },
            {
              "$ref": "#/$defs/temperature"
            }
          ]
        },
        "wb_shift_r": {
          "$ref": "#/$defs/shift"
        },
        "wb_shift_b": {
          "$ref": "#/$defs/shift"
        },
        "dynamic_range": {
          "enum": [
            "DR100",
            "DR200",
            "DR400"
          ]
        },
        "highlight": {
          "$ref": "#/$defs/tone"
        },
        "shadow": {
          "$ref": "#/$defs/tone"
        },
        "color": {
          "$ref": "#/$defs/adjustment"
        },
        "sharpness": {
          "$ref": "#/$defs/adjustment"
        },
        "noise_reduction": {
          "$ref": "#/$defs/adjustment"
        },
        "clarity": {
          "type": "integer",
          "minimum": -5,
          "maximum": 5
        },
        "why": {
          "type": "string"
        }
      },
      "if": {
        "properties": {
          "white_balance": {
            "const": "Kelvin"
          }
        }
      },
      "then": {
        "properties": {
          "kelvin": {
            "$ref": "#/$defs/temperature"
          }
        }
      }
    },
    exposure: {
      "type": "object",
      "additionalProperties": false,
      "required": [
        "aperture",
        "shutter",
        "iso",
        "exp_comp",
        "nd"
      ],
      "properties": {
        "aperture": {
          "type": "string"
        },
        "shutter": {
          "type": "string"
        },
        "iso": {
          "type": "string"
        },
        "exp_comp": {
          "type": "string"
        },
        "nd": {
          "type": "boolean"
        }
      }
    },
    momentPlan: {
      "type": "object",
      "additionalProperties": false,
      "required": [
        "scene",
        "looks",
        "exposure",
        "focus_tip",
        "why"
      ],
      "properties": {
        "scene": {
          "type": "string"
        },
        "looks": {
          "$ref": "#/$defs/list"
        },
        "exposure": {
          "$ref": "#/$defs/exposure"
        },
        "focus_tip": {
          "type": "string"
        },
        "why": {
          "type": "string"
        }
      }
    },
    dayPlan: {
      "type": "object",
      "additionalProperties": false,
      "required": [
        "summary",
        "looks"
      ],
      "properties": {
        "summary": {
          "type": "string"
        },
        "looks": {
          "type": "array",
          "minItems": 1,
          "maxItems": 7,
          "items": {
            "$ref": "#/$defs/dayLook"
          }
        }
      }
    },
    dayLook: {
      "$ref": "#/$defs/fields",
      "required": [
        "when",
        "exposure",
        "tip"
      ],
      "properties": {
        "when": {
          "type": "string"
        },
        "exposure": {
          "$ref": "#/$defs/exposure"
        },
        "tip": {
          "type": "string"
        }
      },
      "unevaluatedProperties": false
    },
  };

  const fields = rules.fields.properties;
  function rule(field) {
    const spec = fields[field];
    return spec.$ref ? rules[spec.$ref.split('/').pop()] : spec;
  }

  // Compare the number of raw object members with the count after JSON.parse. This catches
  // duplicate keys even when one uses escaped letters. Check digits before JS rounds them.
  function parse(text) {
    if (typeof text !== 'string' || text.length > 1048576 || new TextEncoder().encode(text).length > 1048576) {
      throw Error('Keep the JSON file at or below 1 MiB.');
    }
    if (!text.trim()) throw Error('Paste JSON or load the example pack.');
    let depth = 0, members = 0, quoted = false;
    for (let i = 0; i < text.length; i++) {
      const c = text[i];
      if (quoted && c === '\\') { i++; continue; }
      if (c === '"') { quoted = !quoted; continue; }
      if (quoted) continue;
      if (c === ':') members++;
      if ((c === '[' || c === '{') && ++depth > 4) throw Error('Too many nested objects for v1.');
      if (c === ']' || c === '}') depth--;
      if (c === '-' || (c >= '0' && c <= '9')) {
        const first = i;
        while (i + 1 < text.length && /[0-9eE+.-]/.test(text[i + 1])) i++;
        if (!/^-?\d+(?:\.[05]0*)?$/.test(text.slice(first, i + 1))) {
          throw Error('Use plain numbers. Only highlight and shadow allow half steps.');
        }
      }
    }
    let doc;
    try { doc = JSON.parse(text); }
    catch { throw Error('Invalid JSON. Check quotation marks, commas and brackets.'); }
    function count(value) {
      if (typeof value === 'string' && /[\uD800-\uDFFF]/u.test(value)) throw Error('Invalid Unicode in a string.');
      if (!value || typeof value !== 'object') return 0;
      const keys = Object.keys(value);
      return keys.reduce((n, k) => n + count(value[k]), Array.isArray(value) ? 0 : keys.length);
    }
    if (count(doc) !== members) throw Error('A field occurs twice in the same object. Keep one copy.');
    return doc;
  }

  function shape(value, path, ...specs) {
    if (!value || typeof value !== 'object' || Array.isArray(value)) throw Error(path + ' must be an object.');
    for (const spec of specs) {
      for (const key of spec.required) {
        if (!Object.hasOwn(value, key)) throw Error(path + ' is missing ' + key + '.');
      }
      for (const [key, field] of Object.entries(spec.properties)) {
        if (!Object.hasOwn(value, key)) continue;
        const item = value[key];
        if (field.type === 'string' && typeof item !== 'string') throw Error(path + '.' + key + ' must be text.');
        if (field.type === 'boolean' && typeof item !== 'boolean') throw Error(path + '.' + key + ' must be true or false.');
      }
    }
    for (const key of Object.keys(value)) {
      if (!specs.some(spec => Object.hasOwn(spec.properties, key))) throw Error(path + ' has an unknown field ' + key.slice(0, 70) + '.');
    }
  }

  function look(value, path, day) {
    if (day) {
      shape(value, path, rules.fields, rules.dayLook);
      shape(value.exposure, path + '.exposure', rules.exposure);
    } else {
      shape(value, path, rules.fields);
    }
    for (const key of Object.keys(fields)) {
      const item = value[key], spec = rule(key);
      if (spec.enum && !spec.enum.includes(item)) throw Error(path + '.' + key + ' has an unsupported value.');
      if (key === 'kelvin' && item === 0 && value.white_balance !== 'Kelvin') continue;
      const range = key === 'kelvin' ? rules.temperature : spec;
      if (range.minimum === undefined) continue;
      const step = range.multipleOf ?? 1;
      if (!Number.isFinite(item) || item < range.minimum || item > range.maximum || item % step !== 0) {
        throw Error(path + '.' + key + ' must be ' + range.minimum + ' to ' + range.maximum + ' in steps of ' + step + '.');
      }
    }
  }

  function validate(text) {
    const doc = parse(text);
    let kind = 'recipe', looks = [doc];
    if (Array.isArray(doc)) {
      kind = 'list';
      looks = doc;
    } else if (doc && Object.hasOwn(doc, 'summary')) {
      kind = 'day_plan';
      shape(doc, 'Day plan', rules.dayPlan);
      looks = doc.looks;
    } else if (doc && Object.hasOwn(doc, 'scene')) {
      kind = 'moment_plan';
      shape(doc, 'Moment plan', rules.momentPlan);
      shape(doc.exposure, 'Moment plan.exposure', rules.exposure);
      looks = doc.looks;
    }
    if (!Array.isArray(looks) || looks.length < 1 || looks.length > 7) throw Error('Include one to seven looks.');
    looks.forEach((item, i) => look(item, 'Look ' + (i + 1), kind === 'day_plan'));
    return { kind, count: looks.length };
  }

  function download(text) {
    validate(text);
    return new Blob([text], { type: 'application/json;charset=utf-8' });
  }

  function build(values) {
    const recipe = {};
    for (const key of Object.keys(fields)) {
      const spec = rule(key);
      const value = values[key];
      if (key === 'kelvin' && values.white_balance !== 'Kelvin') recipe[key] = 0;
      else if (key === 'kelvin' || spec.minimum !== undefined) {
        if (typeof value !== 'string' || !/^-?\d+(?:\.[05]0*)?$/.test(value)) throw Error('Enter a valid number for ' + key + '.');
        recipe[key] = Number(value);
      } else recipe[key] = value;
    }
    if (!recipe.name?.trim()) throw Error('Give your recipe a name.');
    const text = JSON.stringify(recipe, null, 2) + '\n';
    validate(text);
    return text;
  }

  return { validate, presets, rules, rule, build, download };
})();
if (typeof module !== 'undefined') module.exports = RecipeExchangeV1;
