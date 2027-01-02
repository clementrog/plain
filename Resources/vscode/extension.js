// Plain in VS Code and Cursor: "Open in Plain" in the command palette, and in the menu of a Markdown file.
// Plain put this here and replaces it when it changes: Plain --add-to-vscode, Plain --remove-from-vscode.
// The page is a picture in the editor's own terminal: package.json turns those on as long as this is installed.
const vscode = require('vscode')
const { execFile } = require('child_process')
const { accessSync, constants } = require('fs')
const { homedir } = require('os')
const { basename } = require('path')

const installed = '/Applications/Plain.app/Contents/MacOS/Plain'
const places = ["@PLAIN@", installed, homedir() + installed]
// The tabs of Plain in this window, by file.
const tabs = new Map()

function find() {
  return places.find(app => {
    try {
      accessSync(app, constants.X_OK)
      return true
    } catch {
      return false
    }
  })
}

const say = text => void vscode.window.showInformationMessage(text)

// The Markdown files of the folders open here, newest first, as Plain's list in Rex has them.
function list(app, folders) {
  return new Promise(resolve => execFile(app, ['--list-files', ...folders], { timeout: 20000, maxBuffer: 1 << 24 }, (error, output) => {
    try {
      resolve(JSON.parse(output).items)
    } catch {
      resolve(undefined)
    }
  }))
}

async function pick(app) {
  const folders = (vscode.workspace.workspaceFolders ?? []).filter(folder => folder.uri.scheme === 'file').map(folder => folder.uri.fsPath)
  if (!folders.length) return say('Open a Markdown file or a folder of this Mac first, then choose Open in Plain again.')
  const files = await list(app, folders)
  if (!files) return say('Plain did not answer. Update Plain, then try again.')
  if (!files.length) return say(`No Markdown files in ${folders.map(folder => basename(folder)).join(', ')}.`)
  const rows = files.map(file => ({ label: file.title, description: `${file.subtitle}  ·  ${file.detail}`, uri: vscode.Uri.file(file.id) }))
  return (await vscode.window.showQuickPick(rows, { title: 'Open in Plain', placeHolder: 'Filter files', matchOnDescription: true }))?.uri
}

// `clicked` is the file in the Explorer. From the palette there is none.
async function open(clicked) {
  const app = find()
  if (!app) return say('Plain is not on this Mac. Put it in the Applications folder, then try again.')
  const front = vscode.window.activeTextEditor?.document
  const uri = clicked instanceof vscode.Uri ? clicked : front?.languageId === 'markdown' ? front.uri : await pick(app)
  if (!uri) return
  const name = basename(uri.path)
  if (uri.scheme === 'untitled') return say('Save this file first, then choose Open in Plain again.')
  if (uri.scheme !== 'file') return say(`Plain opens files of this Mac, and ${name} is not one.`)

  // Plain reads the file on disk.
  const unsaved = vscode.workspace.textDocuments.find(document => document.isDirty && document.uri.toString() === uri.toString())
  if (unsaved) {
    const save = 'Save and Open'
    if (await vscode.window.showWarningMessage(`${name} has edits you have not saved.`, save) !== save || !await unsaved.save()) return
  }

  const there = tabs.get(uri.fsPath)
  if (there && !there.exitStatus) return show(there)

  const settings = vscode.workspace.getConfiguration('terminal.integrated')
  if (!settings.get('enableImages')) {
    const on = 'Turn On'
    const answer = await vscode.window.showWarningMessage('Your settings turn off pictures in the terminal (terminal.integrated.enableImages). Plain draws its page with them.', on)
    if (answer !== on) return
    await settings.update('enableImages', true, vscode.ConfigurationTarget.Global)
  }

  // With Plain's other tabs, wherever they are now. The first one goes in an empty column, such as the one VS Code
  // brings back after a restart where Plain was, else beside.
  const names = [...tabs.values()].map(tab => tab.name)
  const groups = vscode.window.tabGroups.all
  const column = groups.find(group => group.tabs.some(tab => tab.input instanceof vscode.TabInputTerminal && names.includes(tab.label)))
    ?? groups.find(group => !group.tabs.length)
  const tab = vscode.window.createTerminal({
    name: `Plain: ${name}`, iconPath: new vscode.ThemeIcon('markdown'), shellPath: app, shellArgs: ['--pane', uri.fsPath],
    // After a reload there is no page to bring back.
    isTransient: true,
    location: { viewColumn: column?.viewColumn ?? vscode.ViewColumn.Beside }
  })
  tabs.set(uri.fsPath, tab)
  await show(tab)
}

// When the command came from the Explorer's side, VS Code gives the keys back to the Explorer after it shows the tab.
async function show(tab) {
  tab.show()
  await tab.processId
  await vscode.commands.executeCommand('workbench.action.focusActiveEditorGroup')
}

exports.activate = context => {
  context.subscriptions.push(
    vscode.commands.registerCommand('plain.open', open),
    vscode.window.onDidCloseTerminal(closed => {
      for (const [file, tab] of tabs) if (tab === closed) tabs.delete(file)
    }))
}
