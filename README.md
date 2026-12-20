# StyleAnnotation

StyleAnnotation is a digital reading and annotation app for organizing documents into workspaces and marking them up with Apple Pencil. It supports PDF and plain-text files, with per-page annotations saved separately for each file.

## Features

### Workspaces
* Create, rename, and delete workspaces for classes, projects, or reading lists.

### Document import and viewing
* Add one or more PDF or plain-text files to a workspace.
* Read multi-page PDFs and paginated plain-text documents in the annotation view.
* When a PDF page has no selectable text, the app attempts to recognize text with Apple Vision OCR.

### Reading layouts
* Toggle between **vertical scrolling** and **horizontal page swiping** directly from the annotation toolbar.
* Keep your current page synced when switching layouts, with previous/next page controls in horizontal mode and automatic persistence of your layout preference.

### Apple Pencil annotation and palm rejection
* Annotate exclusively with Apple Pencil while using finger gestures to scroll vertically or swipe between pages.
* Active palm rejection suppresses accidental scrolling and swiping while your palm rests on the screen or while writing with Apple Pencil.

### Annotation tools
* Highlight with yellow, pink, blue, green, or purple, or choose any hue and shade with the custom color picker.
* Write or draw with black ink.
* Choose from five stroke thicknesses for highlighting and handwriting; the selected thickness is remembered.
* Use PencilKit’s lasso to select, move, and resize handwriting.
* Erase complete handwriting or highlight strokes with the vector eraser.
* **Undo and redo:** Reverse or restore drawing changes.
* **Delete all:** Clear all drawings in a file after confirming the action.
* **Autosave:** Annotation changes are saved automatically per page and again when leaving a document.
* **Appearance:** Choose light or dark mode; the selection is remembered.

## Data storage
Workspace information is saved locally in the app’s Application Support directory. Imported documents are copied into the app’s `WorkspaceFiles` directory, and per-page annotations are saved with their corresponding workspace files.

## Technology
The iOS and iPadOS app is written in Swift and uses SwiftUI, UIKit, PencilKit, PDFKit, and Vision. The repository also includes `demotool.py`, a small, dependency-free Tkinter drawing demo. It demonstrates basic highlighting and note strokes, color selection, undo, redo, and clearing; it is separate from the full Swift app.
