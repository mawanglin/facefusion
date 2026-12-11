from facefusion.types import Locales

LOCALES : Locales =\
{
	'en':
	{
		'help':
		{
			'model': 'choose the model responsible for removing the background',
			'fill_color': 'apply red, green, blue and alpha values to the background',
			'despill_color': 'remove red, green, blue and alpha values from the foreground'
		},
		'uis':
		{
			'model_dropdown': 'BACKGROUND REMOVER MODEL',
			'fill_color_red_number': 'FILL COLOR RED',
			'fill_color_green_number': 'FILL COLOR GREEN',
			'fill_color_blue_number': 'FILL COLOR BLUE',
			'fill_color_alpha_number': 'FILL COLOR ALPHA',
			'despill_color_red_number': 'DESPILL COLOR RED',
			'despill_color_green_number': 'DESPILL COLOR GREEN',
			'despill_color_blue_number': 'DESPILL COLOR BLUE',
			'despill_color_alpha_number': 'DESPILL COLOR ALPHA'
		}
	},
	'zh_CN':
	{
		'help':
		{
			'model': '选择用于移除背景的模型',
			'fill_color': '设置背景填充色的红、绿、蓝与透明度值',
			'despill_color': '设置前景去溢色的红、绿、蓝与透明度值'
		},
		'uis':
		{
			'model_dropdown': '背景移除模型',
			'fill_color_red_number': '背景填充色（红）',
			'fill_color_green_number': '背景填充色（绿）',
			'fill_color_blue_number': '背景填充色（蓝）',
			'fill_color_alpha_number': '背景填充色（透明度）',
			'despill_color_red_number': '前景去溢色（红）',
			'despill_color_green_number': '前景去溢色（绿）',
			'despill_color_blue_number': '前景去溢色（蓝）',
			'despill_color_alpha_number': '前景去溢色（透明度）'
		}
	}
}
