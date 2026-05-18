'use strict';

// Real Chromium against a real OpenWrt LuCI installation. The test opens the
// seeded AmneziaWG interface, edits the AmneziaWG settings tab and verifies
// the client-side validators plus UCI persistence through rpcd.
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const { chromium, expect } = require('@playwright/test');

const URL = process.env.E2E_LUCI_URL;
const PASSWORD = process.env.E2E_PASSWORD;
const ARTIFACTS = '/artifacts';
const ZERO_SESSION = '00000000000000000000000000000000';
const NETWORK_PAGE = `${URL}/cgi-bin/luci/admin/network/network`;

let callId = 0;

async function ubus(request, sid, object, method, args = {}) {
    const response = await request.post(`${URL}/ubus`, {
        data: {
            jsonrpc: '2.0',
            id: ++callId,
            method: 'call',
            params: [sid, object, method, args],
        },
    });
    assert.equal(response.status(), 200, `HTTP /ubus ${object}.${method}`);
    const body = await response.json();
    assert.ok(!body.error, JSON.stringify(body.error));
    assert.ok(Array.isArray(body.result), JSON.stringify(body));
    assert.equal(body.result[0], 0, `ubus ${object}.${method}: ${JSON.stringify(body)}`);
    return body.result[1] || {};
}

async function uciGet(request, sid, option) {
    const value = await ubus(request, sid, 'uci', 'get', {
        config: 'network',
        section: 'awgtest',
        option,
    });
    return value.value;
}

async function screenshot(page, name) {
    if (process.env.E2E_SCREENSHOTS === '1') {
        const file = name.replace(/[^A-Za-z0-9._-]+/g, '_');

        await page.screenshot({ path: `${ARTIFACTS}/${file}.png`, fullPage: true });
    }
}

async function captureFailure(page, name) {
    try {
        await page.screenshot({
            path: `${ARTIFACTS}/failure-${name}.png`,
            fullPage: true,
            timeout: 5000,
        });
    } catch (_) {
        // Failure diagnostics must not hide the original assertion.
    }
    try {
        await fs.writeFile(`${ARTIFACTS}/failure-${name}.html`, await page.content());
    } catch (_) {
        // The page can be unavailable or navigating after a failure.
    }
}

const FIELD_IDS = {
    jc: 'awg_jc',
    jmin: 'awg_jmin',
    jmax: 'awg_jmax',
    s1: 'awg_s1',
    s2: 'awg_s2',
    s3: 'awg_s3',
    s4: 'awg_s4',
    h1: 'awg_h1',
    h2: 'awg_h2',
    h3: 'awg_h3',
    h4: 'awg_h4',
    i1: 'awg_i1',
    i2: 'awg_i2',
    i3: 'awg_i3',
    i4: 'awg_i4',
    i5: 'awg_i5',
    hpk: 'awg_header_protection_key',
    content_padding: 'awg_content_padding_addition',
    rekey: 'awg_rekey_after_time',
    rekey_timeout: 'awg_rekey_timeout',
    reject_after_time: 'awg_reject_after_time',
    keepalive_timeout: 'awg_keepalive_timeout',
    max_handshake_attempts: 'awg_max_handshake_attempts',
};

const FLAG_IDS = {
    random_trailers: 'awg_random_trailers',
    disable_cookies: 'awg_disable_cookies',
};

const PLACEHOLDERS = {
    jc: 'e.g. 4',
    jmin: 'e.g. 64',
    jmax: 'e.g. 205',
    s1: 'e.g. 56',
    s2: 'e.g. 48',
    s3: 'e.g. 32',
    s4: 'e.g. 16',
    h1: 'e.g. 135792468-135903579',
    h2: 'e.g. 864201357-864312468',
    h3: 'e.g. 2198765432-2198876543',
    h4: 'e.g. 4012345678-4012456789',
    i1: '<r 128>',
};

const Hpk = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';
const BadHpk = 'A'.repeat(42) + '==';
const PEER_PUBLIC_KEY = 'B'.repeat(42) + 'E=';
const IMPORT_PRIVATE_KEY = 'D'.repeat(42) + 'E=';
const IMPORT_PEER_PUBLIC_KEY = 'F'.repeat(42) + 'I=';
const IMPORT_PRESHARED_KEY = 'G'.repeat(42) + 'A=';

const IMPORT_CONFIG = [
    '[Interface]',
    `PrivateKey = ${IMPORT_PRIVATE_KEY}`,
    'Address = 10.20.0.2/32',
    'ListenPort = 51821',
    'Jc = 5',
    'Jmin = 50',
    'Jmax = 250',
    'S1 = 22',
    'S2 = 23',
    'S3 = 24',
    'S4 = 25',
    'H1 = 100',
    'H2 = 200',
    'H3 = 300',
    'H4 = 400',
    'I1 = <b 0x0102>',
    'I2 = <r 10>',
    'I3 = <rc 20>',
    'I4 = <rd 30>',
    'I5 = <t>',
    `HeaderProtectionKey = ${Hpk}`,
    'ContentPaddingAddition = 2-4',
    'RekeyAfterTime = 30-40',
    'RekeyTimeout = 6',
    'RejectAfterTime = 190',
    'KeepaliveTimeout = 11-21',
    'MaxHandshakeAttempts = 19',
    'RandomTrailers = ON',
    'DisableCookies = 1',
    '',
    '[Peer]',
    `PublicKey = ${IMPORT_PEER_PUBLIC_KEY}`,
    `PresharedKey = ${IMPORT_PRESHARED_KEY}`,
    'AllowedIPs = 10.20.0.0/24',
    'Endpoint = 192.0.2.1:51822',
    'PersistentKeepAlive = 25',
].join('\n');

const INVALID_PEER_IMPORT_CONFIG = [
    '[Interface]',
    `PrivateKey = ${IMPORT_PRIVATE_KEY}`,
    'Address = 10.30.0.2/32',
    '[Peer]',
    `PublicKey = ${IMPORT_PEER_PUBLIC_KEY}`,
    'PersistentKeepAlive = 70000',
].join('\n');

async function run() {
    assert.ok(URL && PASSWORD, 'E2E_LUCI_URL and E2E_PASSWORD are required');
    const browser = await chromium.launch({ headless: true });
    const context = await browser.newContext({ locale: 'en-US' });
    const page = await context.newPage();
    page.setDefaultTimeout(20000);
    const errors = [];
    const consoleErrors = [];
    const failures = [];
    let authenticated = false;
    let sid;
    page.on('pageerror', (error) => {
        if (authenticated) errors.push(String(error));
    });
    page.on('console', (message) => {
        if (message.type() === 'error') consoleErrors.push(message.text());
    });
    page.on('dialog', (dialog) => dialog.accept());

    async function check(name, action) {
        try {
            await action();
            await screenshot(page, name);
        } catch (error) {
            failures.push({ name, message: error.stack || String(error) });
            console.error(`[FAIL] ${name}: ${error.stack || String(error)}`);
            await captureFailure(page, name);
        }
    }

    function field(key) {
        const option = FIELD_IDS[key];
        return page
            .locator(
                `input[id="widget.cbid.network.awgtest.${option}"], ` +
                    `input[id="cbid.network.awgtest.${option}"]`,
            )
            .first();
    }

    async function fillField(key, value) {
        const loc = field(key);
        await expect(loc).toBeVisible();
        await loc.fill(value);
        await loc.blur();
        await page.waitForTimeout(150);
    }

    async function clearField(key) {
        const loc = field(key);
        if (await loc.count()) {
            await loc.fill('');
            await loc.blur();
        }
    }

    async function clearFields() {
        for (const key of Object.keys(FIELD_IDS)) await clearField(key);
        await page.waitForTimeout(100);
    }

    async function expectInvalid(key, text) {
        const loc = field(key);
        await expect(loc).toHaveClass(/cbi-input-invalid/);
        if (text) {
            const tip = await loc.getAttribute('data-tooltip');
            assert.ok(
                (tip || '').includes(text),
                `${key}: expected tooltip containing "${text}", got "${tip || ''}"`,
            );
        }
    }

    async function expectValid(key) {
        await expect(field(key)).not.toHaveClass(/cbi-input-invalid/);
    }

    function optionInput(section, option) {
        return page
            .locator(
                `input[id="widget.cbid.network.${section}.${option}"], ` +
                    `input[id="cbid.network.${section}.${option}"]`,
            )
            .first();
    }

    function flagInput(key) {
        const option = FLAG_IDS[key];
        return page
            .locator(
                `div[id="widget.cbid.network.awgtest.${option}"] input[type="checkbox"], ` +
                    `div[id="cbid.network.awgtest.${option}"] input[type="checkbox"]`,
            )
            .first();
    }

    async function setFlag(key, checked) {
        const loc = flagInput(key);
        await expect(loc).toBeVisible();
        if ((await loc.isChecked()) !== checked) {
            await loc.click();
            await page.waitForTimeout(150);
        }
    }

    async function openInterfaceModal(tab = 'amneziawg') {
        await page.goto(NETWORK_PAGE, { waitUntil: 'domcontentloaded' });
        const edit = page
            .locator(
                '#cbi-network-awgtest .cbi-button-edit, ' +
                    '.cbi-section-table-row[data-sid="awgtest"] .cbi-button-edit',
            )
            .first();
        await expect(edit).toBeVisible({ timeout: 20000 });
        await edit.click();
        await expect(page.locator('.cbi-modal').first()).toBeVisible({ timeout: 15000 });

        if (tab) {
            const tabLink = page.locator(`.cbi-modal li[data-tab="${tab}"] a`);
            await expect(tabLink).toBeVisible({ timeout: 15000 });
            await tabLink.click();
        }

        if (tab === 'amneziawg') await expect(field('jc')).toBeVisible({ timeout: 15000 });
    }

    async function saveModal() {
        const modal = page.locator('.cbi-modal').first();
        const save = modal.locator('.button-row button.cbi-button-positive').first();
        await expect(save).toBeVisible();
        await save.click();
        await expect(modal).toBeHidden({ timeout: 20000 });
    }

    async function applyChanges() {
        const apply = page.locator('.cbi-page-actions .cbi-dropdown.cbi-button-apply');
        await expect(apply).toBeVisible();
        await apply.click();
    }

    async function saveAndApply() {
        await saveModal();
        await applyChanges();
    }

    async function expectUci(option, expected) {
        await expect
            .poll(() => uciGet(context.request, sid, option), { timeout: 30000 })
            .toBe(expected);
    }

    async function openPeersTab() {
        const tab = page.locator('.cbi-modal li[data-tab="peers"] a');
        await expect(tab).toBeVisible({ timeout: 15000 });
        await tab.click();
        await page.waitForTimeout(300);
    }

    async function openPeerModal(description) {
        await openPeersTab();
        const row = page
            .locator('.cbi-modal .cbi-section-table-row')
            .filter({ hasText: description })
            .first();
        await expect(row).toBeVisible({ timeout: 15000 });
        await row.locator('.cbi-button-edit').last().click();
        await page.waitForTimeout(500);
    }

    try {
        const login = await ubus(context.request, ZERO_SESSION, 'session', 'login', {
            username: 'root',
            password: PASSWORD,
        });
        sid = login.ubus_rpc_session;
        assert.ok(sid && sid !== ZERO_SESSION, 'RPC login did not return session');
        console.log('[PASS] Real ubus HTTP session authentication');

        const loginPage = await page.goto(`${URL}/cgi-bin/luci/`, {
            waitUntil: 'domcontentloaded',
        });
        assert.ok(loginPage, 'LuCI CGI returned no response');
        assert.equal(loginPage.status(), 403, 'Unauthenticated LuCI status');
        assert.equal(
            loginPage.headers()['x-luci-login-required'],
            'yes',
            'LuCI authentication challenge header is missing',
        );
        const password = page.locator('input[name="luci_password"]');
        await password.waitFor();
        const username = page.locator('input[name="luci_username"]');
        if (await username.count()) await username.fill('root');
        await password.fill(PASSWORD);
        await page.locator('button.cbi-button-positive.important').click();
        await password.waitFor({ state: 'detached', timeout: 30000 });
        authenticated = true;
        console.log('[PASS] Real LuCI browser authentication');

        await check('open AmneziaWG interface modal', async () => {
            const response = await page.goto(NETWORK_PAGE, {
                waitUntil: 'domcontentloaded',
            });
            assert.ok(response && response.status() < 400, 'LuCI network page HTTP failure');

            const edit = page
                .locator(
                    '#cbi-network-awgtest .cbi-button-edit, ' +
                        '.cbi-section-table-row[data-sid="awgtest"] .cbi-button-edit',
                )
                .first();
            await expect(edit).toBeVisible({ timeout: 20000 });
            await edit.click();
            await expect(page.locator('.cbi-modal').first()).toBeVisible({ timeout: 15000 });

            const tab = page.locator('.cbi-modal li[data-tab="amneziawg"] a');
            await expect(tab).toBeVisible({ timeout: 15000 });
            await tab.click();
            await expect(field('jc')).toBeVisible({ timeout: 15000 });
            await expect(field('s4')).toBeVisible();
            console.log('[PASS] Network page opens the AmneziaWG settings tab');
        });

        await check('AWG settings tab lists all parameters', async () => {
            for (const key of Object.keys(FIELD_IDS)) {
                await expect(field(key)).toBeVisible();
            }
            for (const key of Object.keys(FLAG_IDS)) {
                await expect(flagInput(key)).toBeAttached();
            }
            for (const [key, placeholder] of Object.entries(PLACEHOLDERS)) {
                await expect(field(key)).toHaveAttribute('placeholder', placeholder);
            }
            console.log('[PASS] All AWG parameters are present with example placeholders');
        });

        await check('Jmin without Jmax', async () => {
            await clearFields();
            await fillField('jmin', '40');
            await expectInvalid('jmin', 'Jmin must not be greater than Jmax');
        });

        await check('Jmin greater than Jmax', async () => {
            await clearFields();
            await fillField('jmin', '100');
            await fillField('jmax', '50');
            await fillField('jmin', '100');
            await expectInvalid('jmin', 'Jmin must not be greater than Jmax');
        });

        await check('Jc requires Jmax', async () => {
            await clearFields();
            await fillField('jc', '4');
            await fillField('jmax', '0');
            await expectInvalid('jc', 'Jc requires a positive Jmax');
        });

        await check('S packet size collision', async () => {
            await clearFields();
            await fillField('s1', '0');
            await fillField('s2', '0');
            await fillField('s3', '0');
            await fillField('s4', '116');
            await expectInvalid('s4', 'S1 and S4 produce the same packet size (148 bytes)');
        });

        await check('Hpk requires S1-S4 >= 12', async () => {
            await clearFields();
            await fillField('hpk', Hpk);
            await fillField('s1', '11');
            await fillField('s2', '12');
            await fillField('s3', '13');
            await fillField('s4', '14');
            await fillField('s1', '11');
            await expectInvalid('s1', 'S1 must be at least 12 when HeaderProtectionKey is set');
        });

        await check('H1 overlap with default H2', async () => {
            await clearFields();
            await fillField('h1', '2');
            await expectInvalid('h1', 'H1 must not overlap with H2');
        });

        await check('explicit H range overlap', async () => {
            await clearFields();
            await fillField('h1', '10-20');
            await fillField('h2', '20-30');
            await expectInvalid('h2', 'H2 must not overlap with H1');
        });

        await check('H1 uint32 upper bound', async () => {
            await clearFields();
            await fillField('h1', '4294967296');
            await expectInvalid('h1', 'H1 must be a number or a range');
        });

        await check('CPS duplicate timestamp', async () => {
            await clearFields();
            await fillField('i1', '<r 10><t><t>');
            await expectInvalid('i1', 'I1 has more than one <t> tag');
        });

        await check('CPS duplicate counter', async () => {
            await clearFields();
            await fillField('i1', '<c><c>');
            await expectInvalid('i1', 'I1 has more than one <c> tag');
        });

        await check('CPS total size limit', async () => {
            await clearFields();
            await fillField('i1', '<r 65536>');
            await expectInvalid('i1', 'I1 is too long, the packet must not exceed 65535 bytes');
        });

        await check('J/S decimal fractions rejected', async () => {
            await clearFields();
            await fillField('jmin', '1.5');
            await expectInvalid('jmin');
            await fillField('jmin', '0');
            await fillField('s1', '12.5');
            await expectInvalid('s1');
        });

        await check('J/S uint16 range bounds', async () => {
            await clearFields();
            await fillField('jmin', 'abc');
            await expectInvalid('jmin');
            await fillField('jmin', '65536');
            await expectInvalid('jmin');
            await fillField('jmin', '999999999999999999999999');
            await expectInvalid('jmin');
            await fillField('jmin', '0');
            await expectValid('jmin');
        });

        await check('J/S negative zero rejected', async () => {
            await clearFields();
            await fillField('jc', '-0');
            await expectInvalid('jc');
            await fillField('jc', '0');
            await fillField('jmin', '-00');
            await expectInvalid('jmin');
            await fillField('jmin', '0');
            await fillField('s1', '-0');
            await expectInvalid('s1');
            await fillField('s1', '0');
            await expectValid('jc');
            await expectValid('jmin');
            await expectValid('s1');
        });

        await check('u16 range field bounds', async () => {
            await clearFields();
            await fillField('rekey', '70000');
            await expectInvalid('rekey');
            await fillField('rekey', '30-20');
            await expectInvalid('rekey');
            await fillField('rekey', '20-30');
            await expectValid('rekey');
            await fillField('rekey', '65536');
            await expectInvalid('rekey');
            await fillField('rekey', '999999999999999999999999');
            await expectInvalid('rekey');
            await fillField('rekey', '0');
            await expectValid('rekey');
        });

        await check('invalid Base64 HeaderProtectionKey rejected', async () => {
            await clearFields();
            await fillField('hpk', BadHpk);
            await expectInvalid('hpk', 'Invalid Base64 key string');
        });

        await check('valid Base64 HeaderProtectionKey accepted', async () => {
            await clearFields();
            await fillField('s1', '12');
            await fillField('s2', '13');
            await fillField('s3', '14');
            await fillField('s4', '15');
            await fillField('hpk', Hpk);
            await expectValid('hpk');
        });

        await check('J/S fields validate decimal uint16 values', async () => {
            const badValues = ['abc', '65536', '-1', '+5', '1.5', '-0', '999999999999999999999999'];
            for (const key of ['jc', 'jmin', 'jmax', 's1', 's2', 's3', 's4']) {
                await clearFields();
                for (const value of badValues) {
                    await fillField(key, value);
                    await expectInvalid(key);
                }
            }
            await clearFields();
            await fillField('jmax', '000205');
            await fillField('jmin', '0000');
            await fillField('jc', '0004');
            await fillField('s1', '00008');
            await fillField('s2', '00009');
            await fillField('s3', '00010');
            await fillField('s4', '00011');
            for (const key of ['jc', 'jmin', 'jmax', 's1', 's2', 's3', 's4'])
                await expectValid(key);
            await clearFields();
            await fillField('jmax', '65535');
            await fillField('jmin', '65535');
            await fillField('jc', '65535');
            for (const key of ['jc', 'jmin', 'jmax']) await expectValid(key);
            for (const key of ['s1', 's2', 's3', 's4']) {
                await clearFields();
                await fillField(key, '65535');
                await expectValid(key);
            }
            console.log('[PASS] J/S uint16 value validation');
        });

        await check('Jmin <= Jmax both directions', async () => {
            await clearFields();
            await fillField('jmin', '40');
            await expectInvalid('jmin', 'Jmin must not be greater than Jmax');
            await fillField('jmax', '205');
            await expectValid('jmin');
            await expectValid('jmax');
            await clearFields();
            await fillField('jmin', '100');
            await fillField('jmax', '50');
            await fillField('jmin', '100');
            await expectInvalid('jmin', 'Jmin must not be greater than Jmax');
            await expectInvalid('jmax', 'Jmax must not be less than Jmin');
            console.log('[PASS] Jmin <= Jmax');
        });

        await check('Jc > 0 requires a positive Jmax', async () => {
            await clearFields();
            await fillField('jc', '4');
            await fillField('jmax', '0');
            await expectInvalid('jc', 'Jc requires a positive Jmax');
            await expectInvalid('jmax', 'Jc requires a positive Jmax');
            await fillField('jmax', '205');
            await expectValid('jc');
            await expectValid('jmax');
            await clearFields();
            await fillField('jc', '0');
            await expectValid('jc');
            console.log('[PASS] Jc requires a positive Jmax');
        });

        await check('S1-S4 packet size collisions for all pairs', async () => {
            const bases = { s1: 148, s2: 92, s3: 64, s4: 32 };
            const pairs = [
                ['s1', 's2', '0', '56'],
                ['s1', 's3', '0', '84'],
                ['s1', 's4', '0', '116'],
                ['s2', 's3', '0', '28'],
                ['s2', 's4', '0', '60'],
                ['s3', 's4', '0', '32'],
            ];
            for (const [first, second, firstValue, secondValue] of pairs) {
                await clearFields();
                await fillField(first, firstValue);
                await fillField(second, secondValue);
                const message =
                    `${first.toUpperCase()} and ${second.toUpperCase()} produce the same ` +
                    `packet size (${bases[first] + Number(firstValue)} bytes)`;
                await expectInvalid(second, message);
            }
            console.log('[PASS] S1-S4 collision pairs');
        });

        await check('Hpk requires every S1-S4 >= 12', async () => {
            for (const key of ['s1', 's2', 's3', 's4']) {
                await clearFields();
                await fillField('s1', '12');
                await fillField('s2', '13');
                await fillField('s3', '14');
                await fillField('s4', '15');
                await fillField('hpk', Hpk);
                await fillField(key, '11');
                await expectInvalid(
                    key,
                    `${key.toUpperCase()} must be at least 12 when HeaderProtectionKey is set`,
                );
            }
            await clearFields();
            await fillField('hpk', Hpk);
            await expectInvalid('hpk', 'S1 must be at least 12 when HeaderProtectionKey is set');
            await clearFields();
            await fillField('s1', '12');
            await fillField('s2', '13');
            await fillField('s3', '14');
            await fillField('s4', '15');
            await fillField('hpk', Hpk);
            await expectValid('hpk');
            console.log('[PASS] HeaderProtectionKey minimum S sizes');
        });

        await check('H1-H4 ranges, bounds and overlaps', async () => {
            const names = { h1: 'H1', h2: 'H2', h3: 'H3', h4: 'H4' };
            for (const key of ['h1', 'h2', 'h3', 'h4']) {
                await clearFields();
                for (const bad of ['abc', '20-10', '4294967296', '1-2-3', '-1']) {
                    await fillField(key, bad);
                    await expectInvalid(
                        key,
                        `${names[key]} must be a number or a range, for example 100-200`,
                    );
                }
            }
            await clearFields();
            await fillField('h1', '100-200');
            await fillField('h2', '300-400');
            await fillField('h3', '500');
            await fillField('h4', '600');
            for (const key of ['h1', 'h2', 'h3', 'h4']) await expectValid(key);
            await clearFields();
            await fillField('h1', '0-100');
            await fillField('h2', '101-200');
            await fillField('h3', '201-4294967294');
            await fillField('h4', '4294967295');
            for (const key of ['h1', 'h2', 'h3', 'h4']) await expectValid(key);
            for (const [key, value, other] of [
                ['h1', '2', 'H2'],
                ['h2', '1', 'H1'],
                ['h2', '3', 'H3'],
                ['h3', '4', 'H4'],
                ['h4', '2', 'H2'],
            ]) {
                await clearFields();
                await fillField(key, value);
                await expectInvalid(key, `${names[key]} must not overlap with ${other}`);
            }
            const pairs = [
                ['h1', 'h2'],
                ['h1', 'h3'],
                ['h1', 'h4'],
                ['h2', 'h3'],
                ['h2', 'h4'],
                ['h3', 'h4'],
            ];
            for (const [first, second] of pairs) {
                await clearFields();
                await fillField(first, '100-200');
                await fillField(second, '150-250');
                await expectInvalid(
                    second,
                    `${names[second]} must not overlap with ${names[first]}`,
                );
            }
            console.log('[PASS] H1-H4 range validation');
        });

        await check('HeaderProtectionKey Base64 validation', async () => {
            const badKeys = [
                'not-a-key',
                'A'.repeat(42) + '=',
                'A'.repeat(44),
                'A'.repeat(42) + 'B=',
                BadHpk,
                'A'.repeat(43) + 'A=',
            ];
            for (const key of badKeys) {
                await clearFields();
                await fillField('s1', '12');
                await fillField('s2', '13');
                await fillField('s3', '14');
                await fillField('s4', '15');
                await fillField('hpk', key);
                await expectInvalid('hpk', 'Invalid Base64 key string');
            }
            await clearFields();
            await fillField('s1', '12');
            await fillField('s2', '13');
            await fillField('s3', '14');
            await fillField('s4', '15');
            await fillField('hpk', Hpk);
            await expectValid('hpk');
            console.log('[PASS] HeaderProtectionKey Base64 validation');
        });

        await check('CPS I1-I5 validation', async () => {
            for (const key of ['i1', 'i2', 'i3', 'i4', 'i5']) {
                const name = key.toUpperCase();
                await clearFields();
                await fillField(key, '<b 0x0102><r 10><rc 20><rd 30><t><c>');
                await expectValid(key);
                await clearFields();
                await fillField(key, '<r 0>');
                await expectValid(key);
                await clearFields();
                await fillField(key, '<r 65535>');
                await expectValid(key);
                await clearFields();
                await fillField(key, '<x>');
                await expectInvalid(key, `${name} has an invalid tag: <x>`);
            }
            const badCases = [
                ['abc', 'must consist of <...> tags, for example <r 128> or <b 0x0102>'],
                ['<r 10', 'must consist of <...> tags, for example <r 128> or <b 0x0102>'],
                ['<r 10>abc', 'must consist of <...> tags, for example <r 128> or <b 0x0102>'],
                ['<r 10> <t>', 'must consist of <...> tags, for example <r 128> or <b 0x0102>'],
                ['<>', 'has an invalid tag: <>'],
                ['<x 1>', 'has an invalid tag: <x 1>'],
                ['<b 0x123>', 'has an invalid tag: <b 0x123>'],
                ['<b 0x>', 'has an invalid tag: <b 0x>'],
                ['<r +10>', 'has an invalid tag: <r +10>'],
                ['<r>', 'has an invalid tag: <r>'],
                ['<r 10><t><t>', 'has more than one <t> tag'],
                ['<c><c>', 'has more than one <c> tag'],
                ['<r 65536>', 'is too long, the packet must not exceed 65535 bytes'],
                ['<r 40000><r 30000>', 'is too long, the packet must not exceed 65535 bytes'],
            ];
            for (const [value, message] of badCases) {
                await clearFields();
                await fillField('i1', value);
                await expectInvalid('i1', `I1 ${message}`);
            }
            console.log('[PASS] CPS I1-I5 validation');
        });

        await check('u16 range fields validation', async () => {
            const keys = [
                'content_padding',
                'rekey',
                'rekey_timeout',
                'reject_after_time',
                'keepalive_timeout',
                'max_handshake_attempts',
            ];
            const message = 'Expecting a value or a range (e.g. 10-20) between 0 and 65535';
            for (const key of keys) {
                for (const bad of ['abc', '70000', '20-10', '65536', '1-2-3', '-1', '20-30-40']) {
                    await clearField(key);
                    await fillField(key, bad);
                    await expectInvalid(key, message);
                }
                for (const good of ['0', '20-30', '65535', '0-65535']) {
                    await clearField(key);
                    await fillField(key, good);
                    await expectValid(key);
                }
            }
            console.log('[PASS] u16 range field validation');
        });

        await check('invalid save does not change UCI', async () => {
            await clearFields();
            await fillField('jmin', '40');
            await expectInvalid('jmin');
            const save = page.locator('.cbi-modal .button-row button.cbi-button-positive');
            await expect(save).toBeVisible();
            await save.click();
            await page.waitForTimeout(700);
            await expect(page.locator('.cbi-modal').first()).toBeVisible();
            assert.notEqual(await uciGet(context.request, sid, 'awg_jmin'), '40');
            console.log('[PASS] Invalid form is not saved to UCI');
        });

        await check('large valid values can be saved', async () => {
            await clearFields();
            await fillField('jc', '0');
            await fillField('jmin', '0');
            await fillField('jmax', '0');
            await fillField('s1', '65535');
            await fillField('s2', '65534');
            await fillField('s3', '65533');
            await fillField('s4', '65532');
            await fillField('rekey', '20-30');
            await expectValid('s1');
            await expectValid('s4');
            await expectValid('rekey');

            const save = page.locator('.cbi-modal .button-row button.cbi-button-positive');
            await save.click();
            await expect(page.locator('.cbi-modal').first()).toBeHidden({ timeout: 20000 });

            // The interface modal only stages changes; Save & Apply commits
            // them to UCI and reloads the network configuration.
            const apply = page.locator('.cbi-page-actions .cbi-dropdown.cbi-button-apply');
            await expect(apply).toBeVisible();
            await apply.click();
            await expect
                .poll(() => uciGet(context.request, sid, 'awg_s1'), { timeout: 60000 })
                .toBe('65535');
            await expect
                .poll(() => uciGet(context.request, sid, 'awg_s4'), { timeout: 30000 })
                .toBe('65532');
            await expect
                .poll(() => uciGet(context.request, sid, 'awg_rekey_after_time'), {
                    timeout: 30000,
                })
                .toBe('20-30');
            console.log('[PASS] Large uint16 and range values persisted to UCI');
        });

        await check('all AWG options are saved to UCI', async () => {
            await openInterfaceModal();
            await clearFields();
            const values = {
                jmax: '205',
                jmin: '40',
                jc: '4',
                s1: '12',
                s2: '13',
                s3: '14',
                s4: '15',
                hpk: Hpk,
                h1: '100-200',
                h2: '300',
                h3: '400',
                h4: '500',
                i1: '<b 0x0102><r 10>',
                i2: '<c>',
                i3: '<t>',
                i4: '<rc 20>',
                i5: '<rd 30>',
                content_padding: '1-2',
                rekey: '20-30',
                rekey_timeout: '5',
                reject_after_time: '180',
                keepalive_timeout: '10-20',
                max_handshake_attempts: '18',
            };
            for (const [key, value] of Object.entries(values)) {
                await fillField(key, value);
                await expectValid(key);
            }
            await setFlag('random_trailers', true);
            await setFlag('disable_cookies', true);
            await saveAndApply();
            for (const [key, value] of Object.entries(values)) {
                await expectUci(FIELD_IDS[key], value);
            }
            await expectUci(FLAG_IDS.random_trailers, '1');
            await expectUci(FLAG_IDS.disable_cookies, '1');
            console.log('[PASS] All AWG options saved to UCI');
        });

        await check('boolean AWG flags can be disabled', async () => {
            await openInterfaceModal();
            await setFlag('random_trailers', false);
            await setFlag('disable_cookies', false);
            await saveAndApply();
            for (const option of [FLAG_IDS.random_trailers, FLAG_IDS.disable_cookies]) {
                await expect
                    .poll(
                        async () => {
                            const value = await uciGet(context.request, sid, option);
                            return value === undefined || value === '0';
                        },
                        { timeout: 30000 },
                    )
                    .toBe(true);
            }
            console.log('[PASS] Boolean AWG flags saved as 0');
        });

        await check('watchdog controls, dependencies and UCI persistence', async () => {
            await openInterfaceModal('general');
            const flag = (section, option) =>
                page
                    .locator(
                        `div[id="widget.cbid.network.${section}.${option}"] input[type="checkbox"], ` +
                            `div[id="cbid.network.${section}.${option}"] input[type="checkbox"]`,
                    )
                    .first();
            const watchdog = flag('awgtest', 'watchdog');
            const nohostroute = flag('awgtest', 'nohostroute');
            const handshake = flag('awgtest', 'handshake_check');
            const interval = optionInput('awgtest', 'watchdog_interval');

            await expect(watchdog).toBeVisible();
            await watchdog.uncheck();
            await expect(interval).toBeHidden();
            await watchdog.check();
            await expect(interval).toBeVisible();

            await interval.fill('9');
            await interval.blur();
            await expect(interval).toHaveClass(/cbi-input-invalid/);
            await interval.fill('10');
            await interval.blur();
            await expect(interval).not.toHaveClass(/cbi-input-invalid/);

            await nohostroute.check();
            await expect(handshake).toBeHidden();
            await nohostroute.uncheck();
            await expect(handshake).toBeVisible();
            await handshake.check();
            await saveAndApply();
            await expectUci('watchdog', '1');
            await expectUci('watchdog_interval', '10');
            await expectUci('handshake_check', '1');

            // Reopen the saved form and verify that the per-peer flag is
            // exposed independently of the interface-wide watchdog.
            await openInterfaceModal();
            await openPeerModal('e2e-peer');
            const peerWatchdog = flag('awgpeer', 'watchdog');
            await expect(peerWatchdog).toBeVisible();
            await expect(peerWatchdog).toBeChecked();
            await peerWatchdog.uncheck();
            await expect(peerWatchdog).not.toBeChecked();
            console.log('[PASS] Watchdog controls and dependencies');
        });

        await check('peer PersistentKeepalive validation', async () => {
            await openInterfaceModal();
            await openPeerModal('e2e-peer');
            const input = optionInput('awgpeer', 'persistent_keepalive');
            await expect(input).toBeVisible({ timeout: 15000 });
            for (const bad of ['abc', '70000', '30-20', '1-2-3', '-1']) {
                await input.fill(bad);
                await input.blur();
                await expect(input).toHaveClass(/cbi-input-invalid/);
            }
            await input.fill('0-60');
            await input.blur();
            await expect(input).not.toHaveClass(/cbi-input-invalid/);
            console.log('[PASS] Peer PersistentKeepalive validation');
        });

        await check('peer configuration export includes AWG options', async () => {
            await openInterfaceModal();
            await openPeerModal('e2e-peer');
            const button = page
                .locator('.cbi-modal button')
                .filter({ hasText: 'Generate configuration' })
                .first();
            await expect(button).toBeVisible({ timeout: 15000 });
            await button.click();
            const config = page.locator('.client-config').first();
            await expect(config).toBeVisible({ timeout: 15000 });
            const text = await config.textContent();
            const expected = [
                'Jc = 4',
                'Jmin = 40',
                'Jmax = 205',
                'S1 = 12',
                'S2 = 13',
                'S3 = 14',
                'S4 = 15',
                'H1 = 100-200',
                'H2 = 300',
                'H3 = 400',
                'H4 = 500',
                'I1 = <b 0x0102><r 10>',
                'I2 = <c>',
                'I3 = <t>',
                'I4 = <rc 20>',
                'I5 = <rd 30>',
                `HeaderProtectionKey = ${Hpk}`,
                'ContentPaddingAddition = 1-2',
                'RekeyAfterTime = 20-30',
                'RekeyTimeout = 5',
                'RejectAfterTime = 180',
                'KeepaliveTimeout = 10-20',
                'MaxHandshakeAttempts = 18',
                '# RandomTrailers not defined',
                '# DisableCookies not defined',
                'PersistentKeepAlive = 25',
            ];
            for (const line of expected)
                assert.ok(text.includes(line), `peer config lacks "${line}"\n${text}`);
            for (const name of ['RandomTrailers', 'DisableCookies'])
                assert.ok(!text.split('\n').some((line) => line.startsWith(name + ' = ')));
            console.log('[PASS] Peer configuration export omits disabled AWG flags');
        });

        await check('full import rejects malformed AWG boolean values', async () => {
            await openInterfaceModal('general');
            await page
                .locator('.cbi-modal button')
                .filter({ hasText: 'Load configuration' })
                .first()
                .click();
            const textarea = page.locator('.cbi-modal textarea').first();
            const button = page
                .locator('.cbi-modal button')
                .filter({ hasText: 'Import settings' })
                .first();
            for (const [key, value] of [
                ['RandomTrailers', 'garbage'],
                ['DisableCookies', '2'],
                ['RandomTrailers', ''],
                ['DisableCookies', ' # comment'],
                ['RandomTrailers', 'invalid\nRandomTrailers = 1'],
                ['DisableCookies', '\nDisableCookies = 0'],
            ]) {
                await textarea.fill(
                    IMPORT_CONFIG.replace(new RegExp(`^${key} = .*$`, 'm'), `${key} = ${value}`),
                );
                await button.click();
                await expect(
                    page.locator('.cbi-modal .alert-message').filter({
                        hasText: `${key} setting is invalid`,
                    }),
                ).toBeVisible();
                await expect(textarea).toBeVisible();
            }
            console.log('[PASS] Invalid AWG boolean imports are rejected before applying');
        });

        await check('full import reports form validation errors', async () => {
            await openInterfaceModal('general');
            await page
                .locator('.cbi-modal button')
                .filter({ hasText: 'Load configuration' })
                .first()
                .click();
            const textarea = page.locator('.cbi-modal textarea').first();
            await textarea.fill(IMPORT_CONFIG.replace(/^Jmin = .*$/m, 'Jmin = 251'));
            await page
                .locator('.cbi-modal button')
                .filter({ hasText: 'Import settings' })
                .first()
                .click();
            await expect(
                page.locator('.cbi-modal .alert-message').filter({
                    hasText: 'Cannot parse configuration:',
                }),
            ).toBeVisible({ timeout: 15000 });
            await expect(textarea).toBeVisible();
            console.log('[PASS] Full import reports invalid Jmin/Jmax');
        });

        await check('full configuration import applies AWG options', async () => {
            await openInterfaceModal('general');
            const load = page
                .locator('.cbi-modal button')
                .filter({ hasText: 'Load configuration' })
                .first();
            await expect(load).toBeVisible({ timeout: 15000 });
            await load.click();
            const textarea = page.locator('.cbi-modal textarea').first();
            await expect(textarea).toBeVisible({ timeout: 15000 });
            await textarea.fill(IMPORT_CONFIG);
            const importButton = page
                .locator('.cbi-modal button')
                .filter({ hasText: 'Import settings' })
                .first();
            await expect(importButton).toBeVisible();
            await importButton.click();
            await page.waitForTimeout(2000);
            const modal = page.locator('.cbi-modal').first();
            if (await modal.isVisible()) {
                const tab = page.locator('.cbi-modal li[data-tab="amneziawg"] a');
                await expect(tab).toBeVisible({ timeout: 15000 });
                await tab.click();
            } else {
                await openInterfaceModal();
            }
            const imported = {
                jc: '5',
                jmin: '50',
                jmax: '250',
                s1: '22',
                s2: '23',
                s3: '24',
                s4: '25',
                h1: '100',
                h2: '200',
                h3: '300',
                h4: '400',
                i1: '<b 0x0102>',
                i2: '<r 10>',
                i3: '<rc 20>',
                i4: '<rd 30>',
                i5: '<t>',
                hpk: Hpk,
                content_padding: '2-4',
                rekey: '30-40',
                rekey_timeout: '6',
                reject_after_time: '190',
                keepalive_timeout: '11-21',
                max_handshake_attempts: '19',
            };
            await expect.poll(() => field('jc').inputValue()).toBe('5');
            for (const [key, value] of Object.entries(imported))
                await expect(field(key)).toHaveValue(value);
            await expect(flagInput('random_trailers')).toBeChecked();
            await expect(flagInput('disable_cookies')).toBeChecked();
            if (await modal.isVisible()) await saveModal();
            await applyChanges();
            for (const [key, value] of Object.entries(imported))
                await expectUci(FIELD_IDS[key], value);
            await expectUci(FLAG_IDS.random_trailers, '1');
            await expectUci(FLAG_IDS.disable_cookies, '1');
            console.log('[PASS] Full configuration import applies AWG options');
        });

        await check('peer configuration export includes enabled AWG flags', async () => {
            await openInterfaceModal();
            await openPeerModal('e2e-peer');
            await page
                .locator('.cbi-modal button')
                .filter({ hasText: 'Generate configuration' })
                .first()
                .click();
            const config = page.locator('.client-config').first();
            await expect(config).toBeVisible({ timeout: 15000 });
            const lines = (await config.textContent()).split('\n');
            for (const name of ['RandomTrailers', 'DisableCookies']) {
                assert.deepEqual(
                    lines.filter((line) => line.startsWith(name + ' = ')),
                    [name + ' = 1'],
                );
            }
            console.log('[PASS] Peer configuration export includes enabled AWG flags');
        });

        await check('imported peer PersistentKeepalive is saved', async () => {
            await openInterfaceModal();
            await openPeerModal('Imported peer configuration');
            const keepalive = page
                .locator('.cbi-modal input[id$=".persistent_keepalive"]:visible')
                .last();
            await expect(keepalive).toHaveValue('25');
            const pubkey = page.locator('.cbi-modal input[id$=".public_key"]:visible').last();
            await expect(pubkey).toHaveValue(IMPORT_PEER_PUBLIC_KEY);
            console.log('[PASS] Imported peer PersistentKeepalive saved');
        });

        await check('peer import rejects invalid PersistentKeepalive', async () => {
            await openInterfaceModal();
            await openPeersTab();
            const importButton = page
                .locator('.cbi-modal button')
                .filter({ hasText: 'Import configuration as peer' })
                .first();
            await expect(importButton).toBeVisible({ timeout: 15000 });
            await importButton.click();
            const textarea = page.locator('.cbi-modal textarea').first();
            await expect(textarea).toBeVisible({ timeout: 15000 });
            await textarea.fill(INVALID_PEER_IMPORT_CONFIG);
            const importButton2 = page
                .locator('.cbi-modal button')
                .filter({ hasText: 'Import settings' })
                .first();
            await expect(importButton2).toBeVisible();
            await importButton2.click();
            await expect(
                page.locator('.cbi-modal .alert-message').filter({
                    hasText: 'PersistentKeepAlive setting is invalid',
                }),
            ).toBeVisible({ timeout: 10000 });
            console.log('[PASS] Peer import rejects invalid PersistentKeepalive');
        });

        await check('rpcd reports all AWG dump fields', async () => {
            const ifaces = await ubus(context.request, sid, 'luci.amneziawg', 'getAwgInstances');
            const drop = (value) => value.replace(/^\(.*\)$/, '');
            const iface = ifaces.awgtest;
            assert.ok(iface, 'awgtest instance missing from getAwgInstances');
            assert.equal(iface.public_key, 'C'.repeat(42) + 'E=');
            assert.equal(iface.listen_port, '51820');
            assert.equal(iface.jc, '4');
            assert.equal(iface.jmin, '40');
            assert.equal(iface.jmax, '205');
            assert.equal(iface.s1, '12');
            assert.equal(iface.s2, '13');
            assert.equal(iface.s3, '14');
            assert.equal(iface.s4, '15');
            assert.equal(iface.h1, '100-200');
            assert.equal(iface.h2, '300');
            assert.equal(iface.h3, '400');
            assert.equal(iface.h4, '500');
            assert.equal(iface.i1, '<b 0x0102>');
            assert.equal(iface.i2, '<c>');
            assert.equal(iface.i3, '<t>');
            assert.equal(iface.i4, '<rc 20>');
            assert.equal(iface.i5, '<rd 30>');
            assert.equal(iface.header_protection_key, '(hidden)');
            assert.equal(iface.content_padding_addition, '1-2');
            assert.equal(iface.rekey_after_time, '20-30');
            assert.equal(iface.rekey_timeout, '5');
            assert.equal(iface.reject_after_time, '180');
            assert.equal(iface.keepalive_timeout, '10-20');
            assert.equal(iface.max_handshake_attempts, '18');
            assert.equal(iface.random_trailers, 'on');
            assert.equal(iface.disable_cookies, 'off');
            assert.equal(iface.fwmark, '0x0');
            assert.equal(drop(iface.name), 'awgtest');
            assert.equal(iface.peers.length, 1);
            const peer = iface.peers[0];
            assert.equal(peer.name, 'e2e-peer');
            assert.equal(peer.public_key, PEER_PUBLIC_KEY);
            assert.equal(peer.endpoint, '192.0.2.1:51822');
            assert.deepEqual(peer.allowed_ips, ['10.20.0.0/24']);
            assert.equal(peer.latest_handshake, '1700000000');
            assert.equal(peer.transfer_rx, '1234');
            assert.equal(peer.transfer_tx, '5678');
            assert.equal(peer.persistent_keepalive, '20-30');
            const empty = ifaces.awgempty;
            assert.ok(empty, 'awgempty instance missing from getAwgInstances');
            for (const name of ['i1', 'i2', 'i3', 'i4', 'i5']) assert.equal(empty[name], null);
            console.log('[PASS] rpcd reports all AWG dump fields');
        });

        await check('status page shows AWG fields and peer keepalive range', async () => {
            const response = await page.goto(`${URL}/cgi-bin/luci/admin/status/amneziawg`, {
                waitUntil: 'domcontentloaded',
            });
            assert.ok(response && response.status() < 400, 'LuCI status page HTTP failure');
            await expect(page.getByRole('heading', { name: 'AmneziaWG Status' })).toBeVisible({
                timeout: 20000,
            });
            await expect(page.getByText('Instance "awgtest"')).toBeVisible({
                timeout: 20000,
            });
            const row = page.locator('tr').filter({ hasText: 'e2e-peer' }).first();
            await expect(row).toBeVisible({ timeout: 15000 });
            await row.locator('div[style*="cursor"]').first().click();
            await expect(page.getByText('every 20-30 seconds')).toBeVisible({
                timeout: 10000,
            });
            await expect(page.getByText('10.20.0.0/24')).toBeVisible();
            await page.getByRole('button', { name: 'Dismiss' }).click();
            const iface = page.locator('p[style*="cursor"]').filter({ hasText: '51820' }).first();
            await expect(iface).toBeVisible();
            await iface.click();
            const details = page.locator('#modal_overlay');
            await expect(details).toBeVisible({ timeout: 10000 });
            await expect(details).toContainText('HeaderProtectionKey: configured');
            for (const line of [
                'Jc: 4',
                'Jmin: 40',
                'Jmax: 205',
                'S1: 12',
                'S2: 13',
                'S3: 14',
                'S4: 15',
                'H1: 100-200',
                'H2: 300',
                'H3: 400',
                'H4: 500',
                'I1: <b 0x0102>',
                'I2: <c>',
                'I3: <t>',
                'I4: <rc 20>',
                'I5: <rd 30>',
                'ContentPaddingAddition: 1-2',
                'RekeyAfterTime: 20-30',
                'RekeyTimeout: 5',
                'RejectAfterTime: 180',
                'KeepaliveTimeout: 10-20',
                'MaxHandshakeAttempts: 18',
                'RandomTrailers: on',
                'DisableCookies: off',
            ]) {
                await expect(details).toContainText(line);
            }
            await page.getByRole('button', { name: 'Dismiss' }).click();
            const empty = page.locator('p[style*="cursor"]').filter({ hasText: '51821' }).first();
            await expect(empty).toBeVisible();
            await empty.click();
            await expect(details).toBeVisible();
            await expect(details).not.toContainText('(null)');
            for (const name of ['I1', 'I2', 'I3', 'I4', 'I5'])
                await expect(details).not.toContainText(name + ':');
            await page.getByRole('button', { name: 'Dismiss' }).click();
            console.log('[PASS] Status page shows AWG fields and peer keepalive range');
        });

        await check('javascript', async () => {
            assert.deepEqual(errors, [], `Browser JavaScript errors: ${errors.join('; ')}`);
            console.log('[PASS] No uncaught browser JavaScript errors');
        });

        if (failures.length) {
            await fs.writeFile(
                `${ARTIFACTS}/failures.txt`,
                failures.map((e) => `${e.name}: ${e.message}`).join('\n\n'),
            );
            throw new Error(
                `${failures.length} E2E checks failed: ` + failures.map((e) => e.name).join(', '),
            );
        }
        if (consoleErrors.length) {
            await fs.writeFile(`${ARTIFACTS}/console-errors.txt`, consoleErrors.join('\n'));
        }
        console.log('[PASS] All real LuCI browser E2E checks passed');
    } catch (error) {
        await captureFailure(page, 'fatal');
        throw error;
    } finally {
        await context.close();
        await browser.close();
    }
}

run().catch((error) => {
    console.error('[FAIL] LuCI browser E2E:', error);
    process.exitCode = 1;
});
