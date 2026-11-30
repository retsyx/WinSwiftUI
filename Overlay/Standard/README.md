# Standard overlay

Swift files here are compiled into every target app module by `objc-lower`.
They pin names that would otherwise be ambiguous between a shim module and the
Windows C runtime or Foundation. See DESIGN.md section 5.2.
