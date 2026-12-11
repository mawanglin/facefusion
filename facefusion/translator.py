import importlib
import os
from typing import Any, List, Optional, Sequence, Tuple, Union

from facefusion.types import Language, LocalePoolSet, Locales

LOCALE_POOL_SET : LocalePoolSet = {}


def resolve_language(language : Optional[str]) -> Language:
	if language:
		normalized = language.strip().lower().replace('-', '_')
		if normalized in ( 'zh', 'zh_cn', 'zh_hans', 'cn' ):
			return 'zh_CN'
	return 'en'


CURRENT_LANGUAGE : Language = resolve_language(os.getenv('FACEFUSION_LANGUAGE'))


def set_language(language : Optional[str]) -> Language:
	global CURRENT_LANGUAGE

	CURRENT_LANGUAGE = resolve_language(language)
	return CURRENT_LANGUAGE


def get_language() -> Language:
	return CURRENT_LANGUAGE


def __autoload__(module_name : str) -> None:
	try:
		__locales__ = importlib.import_module(module_name + '.locales')
		load(__locales__.LOCALES, module_name)
	except ImportError:
		pass


def load(__locales__ : Locales, module_name : str) -> None:
	LOCALE_POOL_SET[module_name] = __locales__


def __lookup__(notation : str, module_name : str, language : Language) -> Optional[str]:
	module_locales = LOCALE_POOL_SET.get(module_name)
	if not module_locales:
		return None
	current : Any = module_locales.get(language)
	if not isinstance(current, dict):
		return None

	for fragment in notation.split('.'):
		if isinstance(current, dict) and fragment in current:
			current = current.get(fragment)
			if isinstance(current, str):
				return current
		else:
			return None

	return None


def get(notation : str, module_name : str = 'facefusion') -> Optional[str]:
	if module_name not in LOCALE_POOL_SET:
		__autoload__(module_name)

	result = __lookup__(notation, module_name, CURRENT_LANGUAGE)
	if result is not None:
		return result
	if CURRENT_LANGUAGE != 'en':
		return __lookup__(notation, module_name, 'en')
	return None


def translate_choices(values : Sequence[Any], group : str, module_name : str = 'facefusion') -> List[Union[Any, Tuple[str, Any]]]:
	if CURRENT_LANGUAGE == 'en':
		return list(values)

	translated : List[Union[Any, Tuple[str, Any]]] = []
	for value in values:
		label = get('options.' + group + '.' + str(value), module_name)
		if label:
			translated.append((label, value))
		else:
			translated.append((str(value), value))
	return translated
