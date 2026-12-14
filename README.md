# StyleAnnotation

StyleAnnotation is a digital reading and annotation app for organizing documents into workspaces and marking them up with a stylus or other input. It supports PDF and plain-text files, with annotations saved separately for each file.

## Features
### Workspaces: 
Create, rename, and delete workspaces for classes, projects, or reading lists.
### Document import: 
Add one or more PDF or plain-text files to a workspace.
PDF and text viewing: Read multi-page PDFs and plain-text documents in the annotation view. When a PDF page has no selectable text, the app attempts to recognize text with Apple Vision OCR.
### Annotation tools:
Highlight with yellow, pink, blue, green, or purple, or choose any hue and shade with the custom color picker.
Write or draw with black ink.
Use PencilKit’s lasso to select, move, and resize handwriting.
Erase complete handwriting or highlight strokes with the vector eraser.
Touch scrolling: Use touch to scroll by default, or enable touch drawing from the annotation toolbar.
Undo and redo: Reverse or restore drawing changes.
Delete all: Clear a file’s drawings after confirming the action.
Autosave: Annotation changes are saved automatically and again when leaving a document.
Appearance: Choose light or dark mode; the selection is remembered.

## Data storage
Workspace information is saved locally in the app’s Application Support directory. Imported documents are copied into the app’s workspace-files directory, and annotations are saved with their corresponding workspace files.

## Technology
The iOS app is written in Swift and uses SwiftUI, PencilKit, PDFKit, and Vision. The repository also includes demotool.py, a small, dependency-free Tkinter drawing demo. It demonstrates basic highlighting and note strokes, color selection, undo, redo, and clearing; it is separate from the full Swift app.
