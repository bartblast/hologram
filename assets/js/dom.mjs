"use strict";

// Reads a form past its fields: a property or method comes from the form's prototypes and runs on
// the form itself.
const FORM_VIEW_HANDLER = {
  get(form, name) {
    const value = Reflect.get(Object.getPrototypeOf(form), name, form);

    return typeof value === "function" ? value.bind(form) : value;
  },

  set(form, name, value) {
    return Reflect.set(Object.getPrototypeOf(form), name, value, form);
  },
};

export default class Dom {
  // Returns what to read a node's properties from and call its methods on, for a node that can be
  // a form. A form's field hides the form's own property or method of the same name: with a field
  // named "tagName", form.tagName is that field. So a form gets a view that reads past its fields.
  // Anything else is returned as it is.
  //
  // The view isn't the form: the DOM refuses it as an argument, and it doesn't equal the form. Use
  // it only inside the function that asked for it, and pass, store, compare and return the node
  // itself. Closures of that function may keep the view, since it reads the live form each time. The
  // view doesn't show properties set on the form object either.
  //
  // The check goes through the object's string tag, since a form made in an iframe's document isn't
  // an instance of this window's HTMLFormElement.
  static wrap(node) {
    return Object.prototype.toString.call(node) === "[object HTMLFormElement]"
      ? new Proxy(node, FORM_VIEW_HANDLER)
      : node;
  }
}
