// Offline regressions for generated AWG configuration import and export.
// LuCI IP/port validation, form/UCI and RPC interactions are stubbed;
// browser.js tests the full LuCI form and rpcd with real OpenWrt.
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');

const protocol = path.resolve(
    __dirname,
    '../../luci-proto-amneziawg/htdocs/luci-static/resources/protocol/amneziawg.js',
);
const src = fs.readFileSync(protocol, 'utf8');
assert.equal((src.match(/\ba AmneziaWG\b/g) || []).length, 0);
assert.equal((src.match(/\ban AmneziaWG\b/g) || []).length, 3);

function get(start, end) {
    const begin = src.indexOf(start);
    const finish = src.indexOf(end, begin + start.length);
    assert.ok(begin >= 0 && finish > begin, `missing parser marker: ${start}`);
    return src.slice(begin, finish);
}

// LuCI supplies String.prototype.format; implement only the placeholders used
// in the extracted code so translated errors remain primitive strings.
Object.defineProperty(String.prototype, 'format', {
    value: function (...args) {
        let index = 0;
        return this.replace(/%[sd]/g, () => String(args[index++]));
    },
});
const translate = (message) => message;

const parseConfig = new Function(
    '_',
    'stubValidator',
    'const ss = {};\n' +
        get('function validateBase64', 'var stubValidator') +
        get('var awgCheckU16Range = function', "o = s.taboption('amneziawg'") +
        get('ss.parseConfig = function', 'function getImportPeer') +
        'return ss.parseConfig;',
)(translate, { apply: () => true });

const privateKey = 'A'.repeat(43) + '=';
const input = '[Interface]\nPrivateKey = ' + privateKey + '\n';
let count = 0;
for (const name of ['RandomTrailers', 'DisableCookies']) {
    const property = 'interface_' + name.toLowerCase();
    for (const [value, expected] of [
        ['on', '1'],
        ['ON', '1'],
        ['1', '1'],
        ['off', '0'],
        ['OFF', '0'],
        ['0', '0'],
    ]) {
        assert.equal(parseConfig(input + name + ' = ' + value)[property], expected);
        count++;
    }
    for (const value of ['garbage', '2', '-1', '1.5', 'true', '', '  ', '# comment']) {
        assert.equal(parseConfig(input + name + ' = ' + value), name + ' setting is invalid');
        count++;
    }
    for (const [directive, expected] of [
        [`  ${name.toUpperCase()} = oN # comment`, '1'],
        [`${name.toLowerCase()}\t=\toFf`, '0'],
        [`${name} = 1\n${name} = 0`, '0'],
        [`${name} = 0\n${name} = 1`, '1'],
        [`# ${name} = invalid`, undefined],
    ]) {
        assert.equal(parseConfig((input + directive).replaceAll('\n', '\r\n'))[property], expected);
        count++;
    }
    for (const [first, second] of [
        ['invalid', '1'],
        ['', '0'],
        ['2', 'on'],
        ['0', 'invalid'],
        ['1', ''],
    ]) {
        assert.equal(
            parseConfig(input + `${name} = ${first}\n${name.toUpperCase()} = ${second}`),
            name + ' setting is invalid',
        );
        count++;
    }
    assert.equal(parseConfig(input)[property], undefined);
    count++;
}
console.log(`[PASS] ${count} offline AWG boolean import assertions`);

for (const value of ['abc', '65536', '30-20', '1-2-3', '-0']) {
    assert.equal(
        parseConfig(input + '[Peer]\nPersistentKeepalive = ' + value),
        'PersistentKeepAlive setting is invalid',
    );
}
for (const value of ['0', 'off', '25', '20-30', '0-65535']) {
    const peer = parseConfig(input + '[Peer]\nPersistentKeepalive = ' + value).peers[0];
    assert.equal(
        peer.peer_persistentkeepalive,
        value === '0' || value === 'off' ? undefined : value,
    );
}
console.log('[PASS] 10 peer keepalive import cases');

const createPeerConfig = new Function(
    's',
    'const o = {};\n' +
        get('o.createPeerConfig = function', 'o.handleGenerateQR = function') +
        'return o.createPeerConfig;',
);

let exportCount = 0;
for (const random of [undefined, '0', '1']) {
    for (const cookies of [undefined, '0', '1']) {
        const s = {
            formvalue: (_, name) =>
                ({
                    public_key: privateKey,
                    awg_random_trailers: random,
                    awg_disable_cookies: cookies,
                })[name],
        };
        const peer = {
            section: { formvalue: (_, name) => (name === 'private_key' ? privateKey : undefined) },
        };
        const config = createPeerConfig(s).call(peer, 'peer', '192.0.2.1', [], [], []);
        for (const [name, value] of [
            ['RandomTrailers', random],
            ['DisableCookies', cookies],
        ]) {
            const lines = config.split('\n').filter((line) => line.startsWith(name + ' = '));
            assert.deepEqual(lines, value === '1' ? [name + ' = 1'] : []);
            const parsed = parseConfig(config);
            assert.equal(
                parsed['interface_' + name.toLowerCase()],
                value === '1' ? '1' : undefined,
            );
            exportCount += 2;
        }
    }
}
console.log(`[PASS] ${exportCount} offline AWG boolean export and round-trip assertions`);

const applyConfig = new Function(
    '_',
    's',
    'uci',
    'getPublicAndPrivateKeyFromPrivate',
    'const ss = {};\n' +
        get('function getImportPeer', 'ss.handleConfigImport = function') +
        'return ss.handleApplyConfig;',
);

async function testApplyConfig() {
    for (const mode of ['full', 'peer']) {
        for (const failure of [
            null,
            'form validation failed',
            'key derivation failed',
            'RandomTrailers setting is invalid',
        ]) {
            const parseFailure = failure === 'RandomTrailers setting is invalid';
            const configuration =
                input + `RandomTrailers = ${parseFailure ? 'invalid' : 'ON'}\nDisableCookies = 0`;
            let cancelled = 0;
            let saves = 0;
            let derivations = 0;
            const formValues = {};
            const error = { firstChild: { data: '' }, style: { display: 'none' } };
            const nodes = {
                querySelector: (selector) =>
                    selector === 'textarea' ? { value: configuration } : error,
                nextElementSibling: { querySelector: () => ({ click: () => cancelled++ }) },
            };
            const s = {
                section: 'awgtest',
                formvalue: () => '',
                getOption: (key) => ({
                    getUIElement: () => ({
                        setValue: (value) => {
                            formValues[key] = value;
                        },
                    }),
                }),
                map: {
                    save: () => {
                        saves++;
                        return failure === 'form validation failed'
                            ? Promise.reject(new Error(failure))
                            : Promise.resolve();
                    },
                },
            };
            const uci = {
                sections: () => [],
                add: () => 'peer',
                set: () => {},
            };
            const deriveKey = () => {
                derivations++;
                return failure === 'key derivation failed'
                    ? Promise.reject(new Error(failure))
                    : Promise.resolve({ pub: 'public', priv: 'private' });
            };
            await applyConfig(translate, s, uci, deriveKey).call({ parseConfig }, mode, nodes, '');
            const reachedForm = !parseFailure && failure !== 'key derivation failed';
            assert.equal(derivations, parseFailure ? 0 : 1);
            assert.equal(saves, reachedForm ? 1 : 0);
            if (mode === 'full' && reachedForm) {
                assert.equal(formValues.awg_random_trailers, '1');
                assert.equal(formValues.awg_disable_cookies, '0');
            } else {
                assert.deepEqual(formValues, {});
            }
            assert.equal(cancelled, failure ? 0 : 1);
            assert.equal(error.style.display, failure ? 'block' : 'none');
            assert.equal(
                error.firstChild.data,
                failure ? 'Cannot parse configuration: ' + failure : '',
            );
        }
    }
    console.log('[PASS] Full and peer import success, parse, form and RPC rejection');
}

testApplyConfig().catch((error) => {
    console.error(error);
    process.exitCode = 1;
});

// Exercise the generated custom form validators without a browser. The real
// LuCI datatype engine is not mocked here: integer bounds are covered by
// browser.js, while these tests independently check AWG cross-field rules.
const buildOptions = new Function(
    '_',
    's',
    'form',
    'let o;\n' +
        get('function validateBase64', 'var stubValidator') +
        get('var awgNames =', '// -- peers') +
        'return o;',
);
const values = {};
const options = {};
buildOptions(
    translate,
    {
        section: 'awgtest',
        formvalue: (_, key) => values[key],
        taboption: (_, type, key) => (options[key] = { type }),
    },
    { Value: 'Value', Flag: 'Flag' },
);
assert.equal(Object.keys(options).length, 25);

let validatorCount = 0;
function checkOptions(settings, keys, expected) {
    for (const key of Object.keys(values)) delete values[key];
    Object.assign(values, settings);
    const valid = keys.every((key) => options[key].validate('awgtest', values[key]) === true);
    assert.equal(valid, expected, JSON.stringify(settings));
    validatorCount++;
}

const junkSizes = ['', '0', '1', '12', '65535'];
for (const jc of junkSizes) {
    for (const min of junkSizes) {
        for (const max of junkSizes) {
            checkOptions(
                { awg_jc: jc, awg_jmin: min, awg_jmax: max },
                ['awg_jc', 'awg_jmin', 'awg_jmax'],
                +min <= +max && (+jc === 0 || +max > 0),
            );
        }
    }
}

const paddingKeys = ['awg_s1', 'awg_s2', 'awg_s3', 'awg_s4'];
const paddingValues = ['', '0', '11', '12', '28', '32', '56', '60', '116', '65535'];
for (const a of paddingValues) {
    for (const b of paddingValues) {
        for (const c of paddingValues) {
            for (const d of paddingValues) {
                const paddings = [a, b, c, d];
                const settings = Object.fromEntries(
                    paddingKeys.map((key, i) => [key, paddings[i]]),
                );
                const sizes = [148 + +a, 92 + +b, 64 + +c, 32 + +d];
                const distinct = new Set(sizes).size === 4;
                checkOptions(settings, paddingKeys, distinct);
                checkOptions(
                    { ...settings, awg_header_protection_key: privateKey },
                    [...paddingKeys, 'awg_header_protection_key'],
                    distinct && paddings.every((value) => +value >= 12),
                );
            }
        }
    }
}

const headerKeys = ['awg_h1', 'awg_h2', 'awg_h3', 'awg_h4'];
for (let a = 0; a < headerKeys.length; a++) {
    for (let b = a + 1; b < headerKeys.length; b++) {
        const first = headerKeys[a];
        const second = headerKeys[b];
        for (const [left, right, expected] of [
            ['100-200', '200-300', false],
            ['100-200', '201-300', true],
            ['100-200', '100', false],
            ['100-200', '99', true],
            ['4294967294-4294967295', '4294967295', false],
            ['4294967295', '4294967294', true],
            ['', String(a + 1), false],
            [String(b + 1), '', false],
        ]) {
            checkOptions({ [first]: left, [second]: right }, headerKeys, expected);
        }
    }
}

for (const key of ['awg_i1', 'awg_i2', 'awg_i3', 'awg_i4', 'awg_i5']) {
    for (const [value, expected] of [
        ['', true],
        ['<r 0>', true],
        ['<b 0x0102><r 65533>', true],
        ['<b 0x0102><r 65534>', false],
        ['<r 65531><c>', true],
        ['<r 65532><t>', false],
        ['<r 65527><c><t>', true],
        ['<r 65528><c><t>', false],
        ['<t><c><t>', false],
        ['<b 0xA>', false],
        ['<rc 65535><rd 1>', false],
        ['<r 999999999999999999999999999999>', false],
        ['<r +1>', false],
        ['<r -0>', false],
    ]) {
        checkOptions({ [key]: value }, [key], expected);
    }
}

for (const key of [
    'awg_content_padding_addition',
    'awg_rekey_after_time',
    'awg_rekey_timeout',
    'awg_reject_after_time',
    'awg_keepalive_timeout',
    'awg_max_handshake_attempts',
]) {
    for (const [value, expected] of [
        ['', true],
        ['0', true],
        ['65535', true],
        ['0-65535', true],
        ['65535-65535', true],
        ['65536', false],
        ['0-65536', false],
        ['65535-0', false],
        ['-0', false],
        ['+0', false],
        ['0-0-0', false],
        ['1.5', false],
        ['999999999999999999999999999999', false],
    ]) {
        checkOptions({ [key]: value }, [key], expected);
    }
}

const hpkKey = 'awg_header_protection_key';
for (const char of 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/') {
    const key = 'A'.repeat(42) + char + '=';
    const canonical = Buffer.from(key, 'base64').toString('base64') === key;
    checkOptions(
        { awg_s1: '12', awg_s2: '12', awg_s3: '12', awg_s4: '12', [hpkKey]: key },
        [hpkKey],
        canonical,
    );
}
console.log(`[PASS] ${validatorCount} generated AWG validator cases`);

// The CPS dump property expressions are valid JavaScript and ucode. Exercise
// this exact fragment offline; the browser fixture exercises real rpcd.
const rpcSource = fs.readFileSync(
    path.resolve(__dirname, '../../luci-proto-amneziawg/root/usr/share/rpcd/ucode/luci.amneziawg'),
    'utf8',
);
const cpsFields = rpcSource.match(/^\s*i[1-5]:.*,$/gm);
assert.equal(cpsFields.length, 5);
const readCps = new Function('record', 'return {' + cpsFields.join('\n') + '};');
for (let mask = 0; mask < 32; mask++) {
    const record = Array(30).fill('');
    const expected = {};
    for (let i = 0; i < 5; i++) {
        const signature = mask & (1 << i) ? '<r ' + (i + 1) + '>' : null;
        record[15 + i] = signature ?? '(null)';
        expected['i' + (i + 1)] = signature;
    }
    assert.deepEqual(readCps(record), expected);
}
console.log('[PASS] 32 CPS RPC null/populated field combinations');
