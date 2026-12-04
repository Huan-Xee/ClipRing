// Package errors adapts Go's standard library to the error API used by gogosseract.
package errors

import (
	"errors"
	"fmt"
)

func New(message string) error                { return errors.New(message) }
func Errorf(format string, args ...any) error { return fmt.Errorf(format, args...) }
func Join(errs ...error) error                { return errors.Join(errs...) }
func Wrap(err error) error                    { return err }
