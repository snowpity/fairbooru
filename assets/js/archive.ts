import { setSesCookie } from './fp';

setSesCookie(document.body.dataset.basePath || '/');
