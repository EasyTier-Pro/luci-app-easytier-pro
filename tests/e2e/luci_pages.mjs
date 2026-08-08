import { createRequire } from 'node:module'
import { mkdir } from 'node:fs/promises'

const [ router, password, state, outputRoot = '/tmp/easytier-pro-e2e' ] = process.argv.slice(2)
const supportedStates = new Set([
	'first-use', 'signed-in-no-token', 'enrolled-no-network', 'connected'
])
if (!router || !password || !supportedStates.has(state))
	throw new Error('usage: node luci_pages.mjs ROUTER PASSWORD ' +
		'(first-use|signed-in-no-token|enrolled-no-network|connected) [OUTPUT_ROOT]')

const require = createRequire(import.meta.url)
const playwrightPath = process.env.PLAYWRIGHT_PATH ||
	'/data/project/easytier-console/node_modules/.pnpm/playwright@1.61.0/node_modules/playwright'
const { chromium } = require(playwrightPath)
const outputDir = `${outputRoot}/${state}`
await mkdir(outputDir, { recursive: true })

const routes = [ 'overview', 'networks', 'settings', 'logs' ]
const viewports = [
	{ name: 'desktop', width: 1440, height: 900 },
	{ name: 'mobile', width: 390, height: 844 }
]
const enrolledState = state === 'enrolled-no-network' || state === 'connected'

function containsSecret(body) {
	return body.includes('"bootstrap_token"') ||
		body.includes('"access_token"') ||
		body.includes('"refresh_token"')
}

async function login(page) {
	await page.goto(`http://${router}/cgi-bin/luci/`, { waitUntil: 'domcontentloaded' })
	const username = page.locator('input[name="luci_username"]')
	if (!await username.count()) return
	await username.waitFor({ state: 'visible', timeout: 15000 })
	await username.fill('root')
	const passwordInput = page.locator('input[name="luci_password"]')
	await passwordInput.fill(password)
	await passwordInput.press('Enter')
	let authenticated = false
	for (let attempt = 0; attempt < 150; attempt += 1) {
		const cookies = await page.context().cookies()
		if (cookies.some((cookie) => cookie.name.startsWith('sysauth'))) {
			authenticated = true
			break
		}
		await page.waitForTimeout(100)
	}
	if (!authenticated) throw new Error('LuCI login did not create a session cookie')
	await page.waitForFunction(() => !document.querySelector('input[name="luci_username"]'), null, {
		timeout: 15000
	})
}

async function assertStateContract(page, route) {
	const viewText = await page.locator('#view').innerText()
	const requiredHeadings = {
		networks: 'Network nodes',
		settings: 'EasyTier Pro settings',
		logs: 'Diagnostics'
	}
	if (requiredHeadings[route] && !viewText.includes(requiredHeadings[route]))
		throw new Error(`${state}/${route}: expected heading ${requiredHeadings[route]}`)

	if (route === 'overview') {
		const required = {
			'first-use': [ 'Connect this router to your EasyTier network', 'Get started' ],
			'signed-in-no-token': [ 'Finish setting up this router', 'Signed in to EasyTier Console' ],
			'enrolled-no-network': [ 'EasyTier Pro', 'No networks joined', 'Networks' ],
			connected: [ 'EasyTier Pro', 'Connected', 'Networks' ]
		}[state]
		for (const text of required) {
			if (!viewText.includes(text))
				throw new Error(`${state}/${route}: missing state marker ${text}`)
		}
		if (enrolledState && !await page.locator('#easytier-pro-network-table').count())
			throw new Error(`${state}/overview: network membership table is missing`)
	}

	if (route === 'networks' && enrolledState) {
		if (!await page.locator('#easytier-pro-network-select').count())
			throw new Error(`${state}/networks: network selector is missing`)
		if (!await page.locator('#easytier-pro-node-host').count())
			throw new Error(`${state}/networks: node list is missing`)
	}

	if (route === 'logs') {
		const expected = state === 'connected'
			? 'Connection looks healthy.'
			: 'Connection needs attention.'
		if (!viewText.includes(expected))
			throw new Error(`${state}/logs: expected ${expected}`)
	}
}

async function assertModalLayout(page, label) {
	await page.waitForFunction(() => {
		const overlay = document.querySelector('#modal_overlay')
		return overlay && Number.parseFloat(getComputedStyle(overlay).opacity) >= 0.99
	}, null, { timeout: 5000 })
	const metrics = await page.evaluate(() => {
		const modal = document.querySelector('.modal')
		const rect = modal?.getBoundingClientRect()
		const controls = Array.from(modal?.querySelectorAll('input, select, button') || [])
		return {
			viewportWidth: innerWidth,
			documentWidth: document.documentElement.scrollWidth,
			left: Math.round(rect?.left || 0),
			right: Math.round(rect?.right || 0),
			width: Math.round(rect?.width || 0),
			controlOverflow: controls.some((control) => {
				const controlRect = control.getBoundingClientRect()
				return controlRect.left < (rect?.left || 0) - 1 ||
					controlRect.right > (rect?.right || 0) + 1
			})
		}
	})
	if (!metrics.width) throw new Error(`${label}: modal is missing`)
	if (metrics.documentWidth > metrics.viewportWidth + 1)
		throw new Error(`${label}: modal causes horizontal overflow`)
	if (metrics.left < -1 || metrics.right > metrics.viewportWidth + 1)
		throw new Error(`${label}: modal is outside the viewport`)
	if (metrics.controlOverflow)
		throw new Error(`${label}: a modal control is outside the modal`)
	return metrics
}

async function exerciseSetupModal(page, viewport) {
	if (state === 'first-use') {
		await page.getByText('Advanced setup', { exact: true }).click()
		await page.getByRole('button', { name: 'Use a device token' }).click()
		await page.locator('.modal input[type="password"]').waitFor({ timeout: 15000 })
		if (await page.locator('.modal input').count() !== 2)
			throw new Error('first-use: direct connection modal fields are incomplete')
		const metrics = await assertModalLayout(page, `${viewport.name}/first-use-token`)
		await page.screenshot({
			path: `${outputDir}/${viewport.name}-overview-token-modal.png`,
			fullPage: true
		})
		await page.getByRole('button', { name: 'Cancel', exact: true }).click()
		return metrics
	}

	if (state === 'signed-in-no-token') {
		await page.getByRole('button', { name: 'Continue setup' }).click()
		const selector = page.locator('#easytier-pro-enrollment-choice')
		await selector.waitFor({ timeout: 15000 })
		const values = await selector.locator('option').evaluateAll((options) =>
			options.map((option) => option.value))
		for (const required of [ 'shared:', 'dedicated:' ]) {
			if (!values.includes(required))
				throw new Error(`signed-in-no-token: enrollment choice ${required} is missing`)
		}
		for (const value of values) {
			if (!/^(local|shared|dedicated):$/.test(value) &&
				!/^(recover|existing):[0-9a-f-]{36}$/.test(value))
				throw new Error(`signed-in-no-token: unsafe enrollment choice value ${value}`)
		}
		const metrics = await assertModalLayout(page, `${viewport.name}/enrollment`)
		await page.screenshot({
			path: `${outputDir}/${viewport.name}-overview-enrollment-modal.png`,
			fullPage: true
		})
		await page.getByRole('button', { name: 'Cancel', exact: true }).click()
		return { ...metrics, enrollmentChoices: values }
	}
	return null
}

async function exerciseNodeDetailModal(page, viewport) {
	const button = page.getByRole('button', { name: 'View details' }).first()
	await button.waitFor({ state: 'visible', timeout: 15000 })
	await button.click()
	const metrics = await assertModalLayout(page, `${viewport.name}/node-detail`)
	const modal = page.locator('.modal')
	const detailText = await modal.innerText()
	for (const label of [ 'Hostname', 'IP address', 'Status', 'Runtime health', 'Machine ID' ]) {
		if (!detailText.includes(label))
			throw new Error(`${viewport.name}/node-detail: missing field ${label}`)
	}
	const invalidTableParts = await modal.evaluate((element) => ({
		rows: Array.from(element.querySelectorAll('table.table tr'))
			.filter((row) => !row.classList.contains('tr')).length,
		cells: Array.from(element.querySelectorAll('table.table th, table.table td'))
			.filter((cell) => !cell.classList.contains(cell.tagName === 'TH' ? 'th' : 'td')).length
	}))
	if (invalidTableParts.rows || invalidTableParts.cells)
		throw new Error(`${viewport.name}/node-detail: table is missing LuCI responsive classes`)
	await page.screenshot({
		path: `${outputDir}/${viewport.name}-networks-node-detail.png`,
		fullPage: true
	})
	await page.getByRole('button', { name: 'Close', exact: true }).click()
	return metrics
}

const browser = await chromium.launch({ headless: true })

for (const viewport of viewports) {
	const context = await browser.newContext({
		viewport: { width: viewport.width, height: viewport.height },
		ignoreHTTPSErrors: true,
		locale: 'en-US'
	})
	const page = await context.newPage()
	const errors = []
	const rpcBodies = []
	page.on('pageerror', (error) => errors.push(`page: ${error.message}`))
	page.on('console', (message) => {
		if (message.type() === 'error') errors.push(`console: ${message.text()}`)
	})
	page.on('response', async (response) => {
		if (!response.url().includes('/ubus/')) return
		try { rpcBodies.push(await response.text()) } catch {}
	})

	await login(page)
	for (const route of routes) {
		errors.length = 0
		await page.goto(`http://${router}/cgi-bin/luci/admin/vpn/easytier-pro/${route}`, {
			waitUntil: 'domcontentloaded'
		})
		await page.waitForFunction(() => !document.querySelector('#view > .spinning'), null, {
			timeout: 20000
		})
		await page.waitForFunction(() => !document.querySelector('#view .spinning'), null, {
			timeout: 30000
		}).catch(() => {})

		const metrics = await page.evaluate(() => {
			const view = document.querySelector('#view')
			const viewRect = view?.getBoundingClientRect()
			const tables = Array.from(view?.querySelectorAll('table.table') || [])
			return {
				title: view?.querySelector('h1, h2')?.textContent?.trim() || '',
				viewportWidth: innerWidth,
				documentWidth: document.documentElement.scrollWidth,
				viewLeft: Math.round(viewRect?.left || 0),
				viewRight: Math.round(viewRect?.right || 0),
				themeHeaderCollisions: view?.querySelectorAll('header').length || 0,
				invalidTableRows: tables.reduce((count, table) => count +
					Array.from(table.querySelectorAll('tr')).filter((row) => !row.classList.contains('tr')).length, 0),
				invalidTableCells: tables.reduce((count, table) => count +
					Array.from(table.querySelectorAll('th, td')).filter((cell) =>
						!cell.classList.contains(cell.tagName === 'TH' ? 'th' : 'td')).length, 0)
			}
		})

		if (!metrics.title) throw new Error(`${viewport.name}/${route}: page has no heading`)
		if (metrics.documentWidth > metrics.viewportWidth + 1)
			throw new Error(`${viewport.name}/${route}: horizontal overflow ${metrics.documentWidth}/${metrics.viewportWidth}`)
		if (metrics.viewLeft < -1 || metrics.viewRight > metrics.viewportWidth + 1)
			throw new Error(`${viewport.name}/${route}: view is outside the viewport`)
		if (metrics.themeHeaderCollisions)
			throw new Error(`${viewport.name}/${route}: plugin content contains a theme header`)
		if (metrics.invalidTableRows || metrics.invalidTableCells)
			throw new Error(`${viewport.name}/${route}: table is missing LuCI responsive classes`)
		await assertStateContract(page, route)
		if (errors.length)
			throw new Error(`${viewport.name}/${route}: ${errors.join('; ')}`)

		await page.screenshot({
			path: `${outputDir}/${viewport.name}-${route}.png`,
			fullPage: true
		})
		let modal = null
		if (route === 'overview') modal = await exerciseSetupModal(page, viewport)
		if (route === 'networks' && enrolledState)
			modal = await exerciseNodeDetailModal(page, viewport)
		if (errors.length)
			throw new Error(`${viewport.name}/${route}: ${errors.join('; ')}`)
		console.log(JSON.stringify({ state, viewport: viewport.name, route, metrics, modal }))
	}

	if (rpcBodies.some(containsSecret))
		throw new Error(`${viewport.name}: LuCI RPC exposed a router-side secret`)
	await context.close()
}

await browser.close()
