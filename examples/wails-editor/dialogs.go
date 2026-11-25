package main

import "github.com/wailsapp/wails/v2/pkg/runtime"

type dialogs interface {
	OpenFile() (string, error)
	SaveFile(suggested string) (string, error)
	Confirm(message string) (bool, error)
}
type wailsDialogs struct{ app *App }

func (d *wailsDialogs) OpenFile() (string, error) {
	return runtime.OpenFileDialog(d.app.ctx, runtime.OpenDialogOptions{})
}
func (d *wailsDialogs) SaveFile(suggested string) (string, error) {
	return runtime.SaveFileDialog(d.app.ctx, runtime.SaveDialogOptions{DefaultFilename: suggested})
}
func (d *wailsDialogs) Confirm(message string) (bool, error) {
	result, err := runtime.MessageDialog(d.app.ctx, runtime.MessageDialogOptions{Type: runtime.QuestionDialog, Message: message, Buttons: []string{"Yes", "No"}, DefaultButton: "No", CancelButton: "No"})
	return result == "Yes", err
}
