'use strict';
'require baseclass';

return baseclass.extend({
	ensureStyles: function() {
		if (document.getElementById('easytier-pro-styles'))
			return;
		var link = document.createElement('link');
		link.id = 'easytier-pro-styles';
		link.rel = 'stylesheet';
		link.href = L.resource('easytier-pro/app.css');
		document.head.appendChild(link);
	}
});
